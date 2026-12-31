// SPDX-License-Identifier: BSD-2-Clause-Patent
// kern.unixnu_next_boot: root writes 1 to send the next restart to fastboot (the PMIC's reboot-reason cell). It does not
// restart by itself. Reading it returns the result of the last write, 0 = never written.
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/errno.h>
#include <sys/kauth.h>
#include <libkern/libkern.h>
#include <string.h>

extern int boot_reset_mark_bootloader(char *text, unsigned cap);   // BootReset.c
extern int boot_reset_clear_bootloader(char *text, unsigned cap);  // BootReset.c

static char uke_next_boot_text[96] = "0";

static int uke_next_boot_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
  if (!req->newptr) return SYSCTL_OUT(req, uke_next_boot_text, strlen(uke_next_boot_text) + 1);
  if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
  char in[4] = {0};
  if (req->newlen < 1 || req->newlen >= sizeof in) return EINVAL;
  const int error = SYSCTL_IN(req, in, req->newlen);
  if (error) return error;
  if (in[0] == '1') {
    return boot_reset_mark_bootloader(uke_next_boot_text, sizeof uke_next_boot_text) ? EIO : 0;
  }
  if (in[0] == '0') {
    return boot_reset_clear_bootloader(uke_next_boot_text, sizeof uke_next_boot_text) ? EIO : 0;
  }
  return EINVAL;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_next_boot, CTLTYPE_STRING | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_next_boot_sysctl, "A",
            "write 1: next restart enters fastboot; write 0: normal boot");
