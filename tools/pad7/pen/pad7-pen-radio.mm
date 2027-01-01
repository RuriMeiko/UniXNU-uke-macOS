// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-pen-radio — CoreBluetooth FE10/FE11/FE12 handshake daemon for Xiaomi Focus Pen (M80p, 8192 levels)
// and Xiaomi Focus Pen Pro (P81c, 16384 levels) on Xiaomi Pad 7 (uke) running macOS 27.3.
//
// Xiaomi active styluses stay asleep (emitting zero Novatek panel frames) until paired over BLE and
// initialized via GATT FE10 / FE11 (write) / FE12 (notify):
//   0x61 (Screen On) -> 0x52 -> 0x00..0x04 -> 0x30/0x31/0x32 (x2 slots) -> 0x33 (time) -> 0x51 (Enable Pen)
//   (plus 0x5f double-tap on P81c; skipped on M80p).
//
// Supports:
//   - System-paired Focus Pen (M80p "Xiaomi Focus Pen" or P81c "Xiaomi Focus Pen Pro")
//   - Already-connected HID/FE10 peripherals
//   - Auto-discovery & Just Works pairing when docked on Pad 7 magnetic strip or advertising FE10/FEF5
//   - Automatic kern.uke_pen_mode selection (1 = M80p, 3 = P81c) from PnP ID (0022:4d80 / 0022:5081)
//   - Low-fixed BLE connection latency (-8) for 8192/16384-level Report 5 pressure streaming
//   - Screen-wake re-activation (0x61 Screen On + 0x51 Enable Pen)
//   - Live BLE battery level (180F/2A19) written to /tmp/pad7-pen-ble.json for Pad7Island

extern "C" {
#include "UkePenRadioProtocol.h"
}
#if __has_include("../../../package/UkePenPower.h")
#import "../../../package/UkePenPower.h"
#else
#import "UkePenPower.h"
#endif
#import <AppKit/AppKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <notify.h>
#import <os/log.h>
#include <sys/sysctl.h>
#include <signal.h>
#include <unistd.h>

static NSString * const kServiceFE10 = @"0000FE10-AA6C-462A-964A-7F2ED5B3E512";
static NSString * const kCharFE11    = @"0000FE11-AA6C-462A-964A-7F2ED5B3E512";
static NSString * const kCharFE12    = @"0000FE12-AA6C-462A-964A-7F2ED5B3E512";
static NSString * const kServiceDevInfo = @"180A";
static NSString * const kCharPnPID      = @"2A50";
static NSString * const kServiceBattery = @"180F";
static NSString * const kCharBattLevel  = @"2A19";
static NSString * const kServiceHID     = @"1812";
static NSString * const kServiceFEF5    = @"FEF5";
static NSString * const kStatusFile     = @"/tmp/pad7-pen-ble.json";

static const NSInteger kConnectionLatencyLowFixed = -8;

extern NSString * const CBManagerIsPrivilegedDaemonKey __attribute__((weak_import));

@interface CBPairingAgent : NSObject
@property(nonatomic, weak) id delegate;
- (NSArray<CBPeer *> *)retrievePairedPeers;
- (BOOL)isPeerPaired:(CBPeer *)peer;
- (void)pairPeer:(CBPeer *)peer useMITM:(BOOL)useMITM;
- (void)respondToPairingRequest:(CBPeer *)peer type:(NSInteger)type accept:(BOOL)accept
                           data:(NSDictionary *)data;
@end

@interface CBCentralManager (Pad7PenRadio)
@property(nonatomic, readonly) CBPairingAgent *sharedPairingAgent;
- (void)setDesiredConnectionLatency:(NSInteger)latency forPeripheral:(CBPeripheral *)peripheral;
@end

static BOOL validHostAddress(NSData *data) {
    if (data.length != UKE_P81C_ADDRESS_BYTES) return NO;
    const uint8_t *b = (const uint8_t *)data.bytes;
    for (int i = 0; i < 6; ++i) if (b[i]) return YES;
    return NO;
}

static NSData *readHostBluetoothAddress(void) {
    io_registry_entry_t chosen = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen");
    if (chosen) {
        id val = CFBridgingRelease(IORegistryEntryCreateCFProperty(chosen, CFSTR("mac-address-bluetooth0"),
                                                                   kCFAllocatorDefault, 0));
        IOObjectRelease(chosen);
        if ([val isKindOfClass:NSData.class] && validHostAddress(val)) return val;
    }
    io_registry_entry_t bt = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/bluetooth");
    if (bt) {
        id val = CFBridgingRelease(IORegistryEntryCreateCFProperty(bt, CFSTR("local-mac-address"),
                                                                   kCFAllocatorDefault, 0));
        IOObjectRelease(bt);
        if ([val isKindOfClass:NSData.class] && validHostAddress(val)) return val;
    }
    return nil;
}

static BOOL isFocusPenName(NSString *name) {
    if (!name.length) return NO;
    NSString *low = name.lowercaseString;
    if ([low containsString:@"focus pen"]) return YES;
    if ([low containsString:@"xiaomi"] && ([low containsString:@"pen"] || [low containsString:@"stylus"])) return YES;
    if ([low containsString:@"m80p"] || [low containsString:@"p81c"] || [low containsString:@"m81"]) return YES;
    return NO;
}

static void setKernelPenMode(uint32_t mode) {
    uint32_t cur = 0;
    size_t sz = sizeof(cur);
    if (sysctlbyname("kern.uke_pen_mode", &cur, &sz, NULL, 0) == 0 && cur == mode) return;
    int rc = sysctlbyname("kern.uke_pen_mode", NULL, NULL, &mode, sizeof(mode));
    fprintf(stderr, "[pad7-pen-radio] set kern.uke_pen_mode=%u rc=%d\n", mode, rc);
}

static BOOL readDockAttached(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("ShengBattery"));
    if (!svc) return NO;
    NSDictionary *dict = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("UkePenPower"),
                                                                           kCFAllocatorDefault, 0));
    IOObjectRelease(svc);
    if (![dict isKindOfClass:NSDictionary.class]) return NO;
    int docked = [dict[@"Docked"] intValue];
    int rev = [dict[@"Reverse"] intValue];
    int tx = [dict[@"TxState"] intValue];
    return (docked == 1) || (rev >= 1 && rev <= 3) || (tx == 201);
}

@interface Pad7PenRadio : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate> {
    UkePenRadioProtocol _proto;
    int _displayNotifyToken;
}
@property(nonatomic, strong) CBCentralManager *central;
@property(nonatomic, strong) CBPairingAgent *pairingAgent;
@property(nonatomic, strong) CBPeripheral *pen;
@property(nonatomic, strong) CBCharacteristic *charFE11;
@property(nonatomic, strong) CBCharacteristic *charFE12;
@property(nonatomic, strong) CBCharacteristic *charPnP;
@property(nonatomic, strong) CBCharacteristic *charBatt;
@property(nonatomic, strong) NSData *hostAddress;
@property(nonatomic, strong) NSTimer *deadlineTimer;
@property(nonatomic, strong) NSTimer *replyFallbackTimer;
@property(nonatomic) CBCharacteristicWriteType writeType;
@property(nonatomic) uint16_t penVid;
@property(nonatomic) uint16_t penPid;
@property(nonatomic) NSInteger bleBattery;
@property(nonatomic) uint8_t pendingOpcode;
@property(nonatomic) BOOL activeLink;
@property(nonatomic) BOOL pairingPending;
@property(nonatomic) BOOL scanning;
@property(nonatomic) BOOL awaitingReply;
@property(nonatomic) BOOL awaitingWrite;
@property(nonatomic) BOOL completed;
@property(nonatomic) BOOL requestedSlot;
@property(nonatomic) BOOL lowLatencyAsked;
@property(nonatomic) NSTimeInterval nextAttempt;
@end

@implementation Pad7PenRadio

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _bleBattery = -1;
    _hostAddress = readHostBluetoothAddress();
    if (!_hostAddress) {
        fprintf(stderr, "[pad7-pen-radio] WARNING: host BT address not in IODeviceTree yet; will retry\n");
    } else {
        const uint8_t *b = (const uint8_t *)_hostAddress.bytes;
        fprintf(stderr, "[pad7-pen-radio] host BT addr=%02x:%02x:%02x:%02x:%02x:%02x\n",
                b[0], b[1], b[2], b[3], b[4], b[5]);
    }

    NSMutableDictionary *opts = [NSMutableDictionary dictionaryWithObject:@NO forKey:CBCentralManagerOptionShowPowerAlertKey];
    if (geteuid() == 0 && &CBManagerIsPrivilegedDaemonKey != NULL && CBManagerIsPrivilegedDaemonKey) {
        opts[CBManagerIsPrivilegedDaemonKey] = @YES;
    }
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue() options:opts];

    __weak Pad7PenRadio *weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:3.0 repeats:YES block:^(NSTimer *t) {
        (void)t;
        @autoreleasepool { [weakSelf tick]; }
    }];

    // Wake pen whenever display turns back on
    _displayNotifyToken = -1;
    notify_register_dispatch("com.apple.iokit.hid.displayStatus", &_displayNotifyToken, dispatch_get_main_queue(), ^(int token) {
        uint64_t state = 0;
        notify_get_state(token, &state);
        if (state != 0) [weakSelf onDisplayWake];
    });

    [self writeStatus:@"init"];
    return self;
}

- (void)writeStatus:(NSString *)phase {
    NSDictionary *d = @{
        @"phase": phase ?: @"",
        @"connected": @(self.pen != nil && self.pen.state == CBPeripheralStateConnected),
        @"ready": @(self.completed),
        @"name": self.pen.name ?: @"",
        @"vid": @(self.penVid),
        @"pid": @(self.penPid),
        @"model": self.penPid == 0x5081 ? @"P81c" : (self.penPid == 0x4d80 ? @"M80p" : @"unknown"),
        @"battery": @(self.bleBattery),
        @"slots": @[@(_proto.slots[0]), @(_proto.slots[1])],
        @"ts": @((long long)NSDate.date.timeIntervalSince1970),
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (json) [json writeToFile:kStatusFile atomically:YES];
}

- (void)clearLink {
    [self.deadlineTimer invalidate]; self.deadlineTimer = nil;
    [self.replyFallbackTimer invalidate]; self.replyFallbackTimer = nil;
    if (self.scanning) { [self.central stopScan]; self.scanning = NO; }
    if (self.pairingAgent) { self.pairingAgent.delegate = nil; self.pairingAgent = nil; }
    self.pairingPending = NO;
    self.pen.delegate = nil;
    self.pen = nil;
    self.charFE11 = nil;
    self.charFE12 = nil;
    self.charPnP = nil;
    self.charBatt = nil;
    self.activeLink = NO;
    self.awaitingReply = NO;
    self.awaitingWrite = NO;
    self.completed = NO;
    self.requestedSlot = NO;
    self.lowLatencyAsked = NO;
    self.pendingOpcode = 0;
    self.bleBattery = -1;
    _proto = UkePenRadioProtocol{};
    [self writeStatus:@"idle"];
}

- (void)setDeadline:(NSTimeInterval)sec phase:(NSString *)phase {
    [self.deadlineTimer invalidate];
    __weak Pad7PenRadio *weakSelf = self;
    self.deadlineTimer = [NSTimer scheduledTimerWithTimeInterval:sec repeats:NO block:^(NSTimer *t) {
        (void)t;
        [weakSelf failPhase:phase error:nil];
    }];
}

- (void)failPhase:(NSString *)phase error:(NSError *)error {
    fprintf(stderr, "[pad7-pen-radio] fail phase=%s opcode=0x%02x err=%s/%ld\n",
            phase.UTF8String, self.pendingOpcode,
            error.domain ? error.domain.UTF8String : "-", (long)error.code);
    [self.replyFallbackTimer invalidate]; self.replyFallbackTimer = nil;
    // M80p does not support 0x61 (Screen On) or 0x5f (P81c body double tap): skip cleanly!
    if (self.pendingOpcode == 0x61 && _proto.step == 0) {
        fprintf(stderr, "[pad7-pen-radio] skipping 0x61 (no reply on M80p), advancing to step 1 (0x52)\n");
        _proto.step = 1;
        self.awaitingReply = NO;
        self.awaitingWrite = NO;
        [self sendNext];
        return;
    }
    if (self.pendingOpcode == 0x5f && uke_pen_radio_skip_double_tap(&_proto)) {
        fprintf(stderr, "[pad7-pen-radio] skipping 0x5f double-tap (M80p/non-Pro)\n");
        self.awaitingReply = NO;
        self.awaitingWrite = NO;
        [self sendNext];
        return;
    }
    CBPeripheral *p = self.pen;
    [self clearLink];
    self.nextAttempt = NSProcessInfo.processInfo.systemUptime + 4.0;
    if (p && p.state != CBPeripheralStateDisconnected) {
        [self.central cancelPeripheralConnection:p];
    }
}

- (void)onDisplayWake {
    if (!self.completed || !self.charFE11 || self.pen.state != CBPeripheralStateConnected) return;
    fprintf(stderr, "[pad7-pen-radio] display wake -> sending 0x61 Screen On + 0x51 Enable Pen\n");
    static const uint8_t screenOn[]  = {0x61, 0x01, 0x01};
    static const uint8_t enablePen[] = {0x51, 0x01, 0x01};
    [self.pen writeValue:[NSData dataWithBytes:screenOn length:sizeof(screenOn)]
       forCharacteristic:self.charFE11 type:self.writeType];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(80 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.charFE11 && self.pen.state == CBPeripheralStateConnected) {
            [self.pen writeValue:[NSData dataWithBytes:enablePen length:sizeof(enablePen)]
               forCharacteristic:self.charFE11 type:self.writeType];
        }
    });
}

- (void)tick {
    if (!self.hostAddress) self.hostAddress = readHostBluetoothAddress();
    if (self.central.state != CBManagerStatePoweredOn) return;
    if (self.pen) {
        // Periodic battery read if connected
        if (self.completed && self.charBatt && (self.charBatt.properties & CBCharacteristicPropertyRead) && self.bleBattery < 0) {
            [self.pen readValueForCharacteristic:self.charBatt];
        }
        return;
    }
    if (NSProcessInfo.processInfo.systemUptime < self.nextAttempt) return;

    // 1. Check already-connected peripherals exposing FE10 or HID (1812)
    NSArray<CBPeripheral *> *connected = [self.central retrieveConnectedPeripheralsWithServices:@[
        [CBUUID UUIDWithString:kServiceFE10],
        [CBUUID UUIDWithString:kServiceHID],
    ]];
    for (CBPeripheral *p in connected) {
        if (isFocusPenName(p.name)) {
            fprintf(stderr, "[pad7-pen-radio] found already-connected pen: %s\n", p.name.UTF8String);
            [self selectAndConnect:p needPair:NO];
            return;
        }
    }

    // 2. Check system-bonded peers via CBPairingAgent
    CBPairingAgent *agent = [self.central respondsToSelector:@selector(sharedPairingAgent)]
        ? self.central.sharedPairingAgent : nil;
    if ([agent respondsToSelector:@selector(retrievePairedPeers)]) {
        NSMutableArray<NSUUID *> *ids = [NSMutableArray array];
        for (CBPeer *peer in [agent retrievePairedPeers]) {
            if (peer.identifier) [ids addObject:peer.identifier];
        }
        if (ids.count) {
            for (CBPeripheral *cand in [self.central retrievePeripheralsWithIdentifiers:ids]) {
                if (isFocusPenName(cand.name)) {
                    fprintf(stderr, "[pad7-pen-radio] found system-paired pen: %s\n", cand.name.UTF8String);
                    [self selectAndConnect:cand needPair:NO];
                    return;
                }
            }
        }
    }

    // 3. Scan for unpaired Focus Pen (when docked or periodically)
    if (!self.scanning) {
        BOOL docked = readDockAttached();
        fprintf(stderr, "[pad7-pen-radio] scanning for Focus Pen (docked=%d)...\n", docked);
        // Scan all services (nil) briefly when docked, or FE10/FEF5/HID otherwise
        NSArray<CBUUID *> *svcs = docked ? nil : @[
            [CBUUID UUIDWithString:kServiceFE10],
            [CBUUID UUIDWithString:kServiceFEF5],
            [CBUUID UUIDWithString:kServiceHID],
        ];
        [self.central scanForPeripheralsWithServices:svcs
                                             options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @NO}];
        self.scanning = YES;
        [self writeStatus:@"scanning"];
    }
}

- (void)selectAndConnect:(CBPeripheral *)peripheral needPair:(BOOL)needPair {
    if (self.scanning) { [self.central stopScan]; self.scanning = NO; }
    self.pen = peripheral;
    self.pen.delegate = self;
    if (needPair && [self.central respondsToSelector:@selector(sharedPairingAgent)]) {
        self.pairingAgent = self.central.sharedPairingAgent;
        if ([self.pairingAgent respondsToSelector:@selector(pairPeer:useMITM:)]) {
            self.pairingAgent.delegate = (id)self;
        } else {
            self.pairingAgent = nil;
        }
    }
    [self writeStatus:@"connecting"];
    [self setDeadline:15.0 phase:@"connect"];
    BOOL already = (peripheral.state == CBPeripheralStateConnected);
    [self.central connectPeripheral:peripheral options:nil];
    if (already && peripheral.state == CBPeripheralStateConnected) {
        [self centralManager:self.central didConnectPeripheral:peripheral];
    }
}

#pragma mark - CBCentralManagerDelegate

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    fprintf(stderr, "[pad7-pen-radio] central state=%ld\n", (long)central.state);
    if (central.state == CBManagerStatePoweredOn) {
        [self tick];
    } else {
        [self clearLink];
    }
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *,id> *)advertisementData RSSI:(NSNumber *)RSSI {
    NSString *name = peripheral.name ?: advertisementData[CBAdvertisementDataLocalNameKey];
    NSArray<CBUUID *> *advSvcs = advertisementData[CBAdvertisementDataServiceUUIDsKey];
    BOOL hasFE10 = NO;
    for (CBUUID *u in advSvcs) {
        if ([u isEqual:[CBUUID UUIDWithString:kServiceFE10]] || [u isEqual:[CBUUID UUIDWithString:kServiceFEF5]]) {
            hasFE10 = YES;
        }
    }
    if (!isFocusPenName(name) && !hasFE10) return;
    fprintf(stderr, "[pad7-pen-radio] discovered pen name=%s rssi=%d hasFE10=%d\n",
            name ? name.UTF8String : "(unnamed)", RSSI.intValue, hasFE10);
    [self selectAndConnect:peripheral needPair:YES];
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (peripheral != self.pen || self.activeLink) return;
    self.activeLink = YES;
    if (self.pairingAgent && [self.pairingAgent respondsToSelector:@selector(isPeerPaired:)] &&
        ![self.pairingAgent isPeerPaired:peripheral]) {
        self.pairingPending = YES;
        [self writeStatus:@"pairing"];
        [self setDeadline:20.0 phase:@"pairing"];
        fprintf(stderr, "[pad7-pen-radio] requesting Just Works pairing...\n");
        [self.pairingAgent pairPeer:peripheral useMITM:NO];
        return;
    }
    [self startDiscovery];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral == self.pen) [self failPhase:@"connect" error:error];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral != self.pen) return;
    fprintf(stderr, "[pad7-pen-radio] disconnected code=%ld\n", (long)error.code);
    [self clearLink];
    self.nextAttempt = NSProcessInfo.processInfo.systemUptime + 2.0;
}

#pragma mark - CBPairingAgentDelegate

- (void)pairingAgent:(CBPairingAgent *)agent peerDidRequestPairing:(CBPeer *)peer
                type:(NSInteger)type passkey:(NSNumber *)passkey {
    if (peer != self.pen) return;
    BOOL accept = (type == 0);
    fprintf(stderr, "[pad7-pen-radio] pairing request type=%ld passkey=%s accept=%d\n",
            (long)type, passkey ? passkey.description.UTF8String : "-", accept);
    [agent respondToPairingRequest:peer type:type accept:accept data:nil];
}

- (void)pairingAgent:(CBPairingAgent *)agent peerDidCompletePairing:(CBPeer *)peer {
    if (peer != self.pen) return;
    self.pairingPending = NO;
    agent.delegate = nil;
    fprintf(stderr, "[pad7-pen-radio] pairing completed!\n");
    [self startDiscovery];
}

- (void)pairingAgent:(CBPairingAgent *)agent peerDidFailToCompletePairing:(CBPeer *)peer error:(NSError *)error {
    if (peer != self.pen) return;
    [self failPhase:@"pairing" error:error];
}

#pragma mark - Discovery & FE11/FE12 Handshake

- (void)startDiscovery {
    fprintf(stderr, "[pad7-pen-radio] discovering FE10 / 180A / 180F...\n");
    [self writeStatus:@"discovering"];
    [self setDeadline:8.0 phase:@"discoverServices"];
    [self.pen discoverServices:@[
        [CBUUID UUIDWithString:kServiceFE10],
        [CBUUID UUIDWithString:kServiceDevInfo],
        [CBUUID UUIDWithString:kServiceBattery],
    ]];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (peripheral != self.pen) return;
    if (error) { [self failPhase:@"discoverServices" error:error]; return; }
    BOOL foundFE10 = NO;
    for (CBService *s in peripheral.services) {
        if ([s.UUID isEqual:[CBUUID UUIDWithString:kServiceDevInfo]]) {
            [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:kCharPnPID]] forService:s];
        } else if ([s.UUID isEqual:[CBUUID UUIDWithString:kServiceBattery]]) {
            [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:kCharBattLevel]] forService:s];
        } else if ([s.UUID isEqual:[CBUUID UUIDWithString:kServiceFE10]]) {
            foundFE10 = YES;
            [self setDeadline:8.0 phase:@"discoverFE10Chars"];
            [peripheral discoverCharacteristics:@[
                [CBUUID UUIDWithString:kCharFE11],
                [CBUUID UUIDWithString:kCharFE12],
            ] forService:s];
        }
    }
    if (!foundFE10) {
        [self failPhase:@"noFE10" error:nil];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (peripheral != self.pen) return;
    if ([service.UUID isEqual:[CBUUID UUIDWithString:kServiceDevInfo]]) {
        for (CBCharacteristic *c in service.characteristics) {
            if ([c.UUID isEqual:[CBUUID UUIDWithString:kCharPnPID]]) {
                self.charPnP = c;
                [peripheral readValueForCharacteristic:c];
            }
        }
        return;
    }
    if ([service.UUID isEqual:[CBUUID UUIDWithString:kServiceBattery]]) {
        for (CBCharacteristic *c in service.characteristics) {
            if ([c.UUID isEqual:[CBUUID UUIDWithString:kCharBattLevel]]) {
                self.charBatt = c;
                if (c.properties & CBCharacteristicPropertyRead) [peripheral readValueForCharacteristic:c];
                if (c.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))
                    [peripheral setNotifyValue:YES forCharacteristic:c];
            }
        }
        return;
    }
    if (![service.UUID isEqual:[CBUUID UUIDWithString:kServiceFE10]]) return;
    for (CBCharacteristic *c in service.characteristics) {
        if ([c.UUID isEqual:[CBUUID UUIDWithString:kCharFE11]]) self.charFE11 = c;
        if ([c.UUID isEqual:[CBUUID UUIDWithString:kCharFE12]]) self.charFE12 = c;
    }
    if (error || !self.charFE11 || !self.charFE12) {
        [self failPhase:@"discoverFE10Chars" error:error];
        return;
    }
    NSUInteger withoutAck = (self.charFE11.properties & CBCharacteristicPropertyWriteWithoutResponse)
        ? [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse] : 0;
    NSUInteger withAck = (self.charFE11.properties & CBCharacteristicPropertyWrite)
        ? [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse] : 0;
    self.writeType = (withoutAck >= UKE_P81C_CONFIG_BYTES)
        ? CBCharacteristicWriteWithoutResponse : CBCharacteristicWriteWithResponse;
    fprintf(stderr, "[pad7-pen-radio] FE11/FE12 ready mtu=%lu/%lu writeType=%ld\n",
            (unsigned long)withAck, (unsigned long)withoutAck, (long)self.writeType);
    if (!self.lowLatencyAsked && [self.central respondsToSelector:@selector(setDesiredConnectionLatency:forPeripheral:)]) {
        self.lowLatencyAsked = YES;
        [self.central setDesiredConnectionLatency:kConnectionLatencyLowFixed forPeripheral:peripheral];
    }
    [self setDeadline:8.0 phase:@"subscribeFE12"];
    [peripheral setNotifyValue:YES forCharacteristic:self.charFE12];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != self.pen || characteristic != self.charFE12) return;
    if (error || !characteristic.isNotifying) {
        [self failPhase:@"subscribeFE12" error:error];
        return;
    }
    [self writeStatus:@"handshaking"];
    [self sendNext];
}

- (void)sendNext {
    if (!self.charFE11 || !self.charFE12.isNotifying || self.awaitingReply || self.awaitingWrite || self.completed) return;
    if (!self.hostAddress) self.hostAddress = readHostBluetoothAddress();
    if (!self.hostAddress) { [self failPhase:@"noHostAddr" error:nil]; return; }

    // For M80p (PID 0x4d80), skip step 16 (0x5f double-tap) proactively once we reach it!
    uint8_t packet[UKE_P81C_CONFIG_BYTES];
    uint32_t now = (uint32_t)NSDate.date.timeIntervalSince1970;
    size_t sz = uke_pen_radio_request(&_proto, (const uint8_t *)self.hostAddress.bytes, now, packet);
    if (sz > 0 && packet[0] == 0x5f && self.penPid == 0x4d80) {
        uke_pen_radio_skip_double_tap(&_proto);
        sz = 0;
    }
    if (!sz) {
        [self.deadlineTimer invalidate]; self.deadlineTimer = nil;
        self.completed = YES;
        fprintf(stderr, "[pad7-pen-radio] FOCUS PEN RADIO READY! model=%s slots=%u/%u\n",
                self.penPid == 0x5081 ? "P81c" : "M80p", _proto.slots[0], _proto.slots[1]);
        [self writeStatus:@"ready"];
        return;
    }
    self.pendingOpcode = packet[0];
    if (self.pendingOpcode == 0x04) self.requestedSlot = YES;
    [self setDeadline:4.0 phase:@"FE12Reply"];
    if (self.writeType == CBCharacteristicWriteWithoutResponse && !self.pen.canSendWriteWithoutResponse) return;
    self.awaitingReply = YES;
    self.awaitingWrite = (self.writeType == CBCharacteristicWriteWithResponse);
    fprintf(stderr, "[pad7-pen-radio] tx step=%u op=0x%02x len=%zu\n", _proto.step, self.pendingOpcode, sz);
    [self.pen writeValue:[NSData dataWithBytes:packet length:sz]
       forCharacteristic:self.charFE11 type:self.writeType];

    if (self.charFE12.properties & CBCharacteristicPropertyRead) {
        __weak Pad7PenRadio *weakSelf = self;
        self.replyFallbackTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:NO block:^(NSTimer *t) {
            (void)t;
            if (weakSelf.awaitingReply && weakSelf.charFE12) {
                [weakSelf.pen readValueForCharacteristic:weakSelf.charFE12];
            }
        }];
    }
}

- (void)peripheralIsReadyToSendWriteWithoutResponse:(CBPeripheral *)peripheral {
    if (peripheral == self.pen) [self sendNext];
}

- (void)peripheral:(CBPeripheral *)peripheral didWriteValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != self.pen || characteristic != self.charFE11 || !self.awaitingWrite) return;
    if (error) { [self failPhase:@"FE11Write" error:error]; return; }
    self.awaitingWrite = NO;
    if (!self.awaitingReply) [self sendNext];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral != self.pen) return;
    if (characteristic == self.charPnP && !error && characteristic.value.length >= 7) {
        const uint8_t *p = (const uint8_t *)characteristic.value.bytes;
        self.penVid = (uint16_t)p[1] | ((uint16_t)p[2] << 8);
        self.penPid = (uint16_t)p[3] | ((uint16_t)p[4] << 8);
        fprintf(stderr, "[pad7-pen-radio] PnP ID vid=0x%04x pid=0x%04x\n", self.penVid, self.penPid);
        if (self.penVid == 0x0022 && self.penPid == 0x5081) {
            setKernelPenMode(3); // Focus Pen Pro P81c
        } else if (self.penVid == 0x0022 && self.penPid == 0x4d80) {
            setKernelPenMode(1); // Focus Pen M80p
        }
        [self writeStatus:self.completed ? @"ready" : @"handshaking"];
        return;
    }
    if (characteristic == self.charBatt && !error && characteristic.value.length >= 1) {
        uint8_t pct = ((const uint8_t *)characteristic.value.bytes)[0];
        if (pct <= 100) {
            self.bleBattery = pct;
            fprintf(stderr, "[pad7-pen-radio] BLE battery=%u%%\n", pct);
            [self writeStatus:self.completed ? @"ready" : @"handshaking"];
        }
        return;
    }
    if (characteristic != self.charFE12 || !self.awaitingReply) return;
    if (error || !characteristic.value.length) return;
    {
        const uint8_t *b = (const uint8_t *)characteristic.value.bytes;
        fprintf(stderr, "[pad7-pen-radio] rx FE12 (%lu B):", (unsigned long)characteristic.value.length);
        for (NSUInteger i = 0; i < characteristic.value.length; ++i) fprintf(stderr, " %02x", b[i]);
        fprintf(stderr, "\n");
    }
    const enum UkePenRadioReply r = uke_pen_radio_accept(&_proto,
                                                         (const uint8_t *)characteristic.value.bytes,
                                                         characteristic.value.length);
    if (r == UkePenRadioUnrelated) return;
    if (r == UkePenRadioNoSlot) { [self failPhase:@"noSlot" error:nil]; return; }
    if (r != UkePenRadioAccepted) {
        fprintf(stderr, "[pad7-pen-radio] malformed FE12 reply op=0x%02x len=%lu\n",
                self.pendingOpcode, (unsigned long)characteristic.value.length);
        return;
    }
    [self.replyFallbackTimer invalidate]; self.replyFallbackTimer = nil;
    self.awaitingReply = NO;
    fprintf(stderr, "[pad7-pen-radio] ack step=%u op=0x%02x\n", _proto.step - 1, self.pendingOpcode);
    [self sendNext];
}

@end

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    setvbuf(stderr, NULL, _IOLBF, 0);
    @autoreleasepool {
        fprintf(stderr, "[pad7-pen-radio] starting Xiaomi Focus Pen (M80p/P81c) BLE agent (uid=%u)...\n",
                (unsigned)geteuid());
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Pad7PenRadio *radio = [[Pad7PenRadio alloc] init];
        (void)radio;
        [NSApp run];
    }
    return 0;
}
