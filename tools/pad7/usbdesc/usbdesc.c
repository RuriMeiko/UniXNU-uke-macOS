// Gives the tablet's USB controller a device description, the step configd does on iOS.  usbdesc IFACE...  (no names: only show)
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
typedef const struct __C *Ref;
extern IOReturn IOUSBDeviceControllerCreate(CFAllocatorRef, Ref *);
extern IOReturn IOUSBDeviceControllerSetDescription(Ref, Ref);
extern Ref IOUSBDeviceDescriptionCreateFromController(CFAllocatorRef, Ref);
extern Ref IOUSBDeviceDescriptionCreateFromDefaults(CFAllocatorRef);
extern void IOUSBDeviceDescriptionRemoveAllConfigurations(Ref);
extern int IOUSBDeviceDescriptionAppendConfiguration(Ref, CFStringRef, UInt8, UInt8);
extern int IOUSBDeviceDescriptionAppendInterfaceToConfiguration(Ref, int, CFStringRef);
extern void IOUSBDeviceDescriptionSetSerialString(Ref, CFStringRef);
extern CFArrayRef IOUSBDeviceDescriptionCopyInterfaces(Ref);
int main(int c, char **v) {
  Ref k = 0; IOReturn r = IOUSBDeviceControllerCreate(0, &k); printf("controller %d r=%x\n", k != 0, r); if (r || !k) return 1;
  Ref d = IOUSBDeviceDescriptionCreateFromController(0, k); printf("description from controller %d\n", d != 0);
  if (!d) { d = IOUSBDeviceDescriptionCreateFromDefaults(0); printf("from defaults %d\n", d != 0); } if (!d) return 2;
  fflush(stdout); CFTypeRef a = IOUSBDeviceDescriptionCopyInterfaces(d); if (a) CFShow(a);
  if (c < 2) return 0;
  IOUSBDeviceDescriptionSetSerialString(d, CFSTR("UKEPAD700001"));
  IOUSBDeviceDescriptionRemoveAllConfigurations(d);
  int n = IOUSBDeviceDescriptionAppendConfiguration(d, CFSTR("uke"), 0xc0, 250); printf("configuration %d\n", n);
  for (int i = 1; i < c; i++) { CFStringRef s = CFStringCreateWithCString(0, v[i], kCFStringEncodingUTF8); printf("interface %s -> %d\n", v[i], IOUSBDeviceDescriptionAppendInterfaceToConfiguration(d, n, s)); }
  r = IOUSBDeviceControllerSetDescription(k, d); printf("set r=%x\n", r); return r != 0;
}
