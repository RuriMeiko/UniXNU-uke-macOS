// SPDX-License-Identifier: BSD-2-Clause-Patent
#include "UkePenFrames.h"
#include <sys/errno.h>
#include <sys/kauth.h>
#include <sys/sysctl.h>
#include <kern/kalloc.h>

static int
sysctl_uke_pen_frame SYSCTL_HANDLER_ARGS
{
    if (!kauth_cred_issuser(kauth_cred_get())) return EPERM;
    if (req->newptr) return EPERM;
    if (!req->oldptr) return SYSCTL_OUT(req, NULL, sizeof(struct UkePenFrame));
    if (req->oldlen < sizeof(struct UkePenFrame)) return ENOMEM;
    struct UkePenFrame *record = kalloc_data(sizeof(*record), Z_WAITOK);
    if (!record) return ENOMEM;
    const size_t length = uke_pen_frame_take(record);
    const int result = length ? SYSCTL_OUT(req, record, length) : 0;
    kfree_data(record, sizeof(*record));
    return result;
}

SYSCTL_PROC(_kern, OID_AUTO, uke_pen_frame,
    CTLTYPE_OPAQUE | CTLFLAG_RD | CTLFLAG_LOCKED | CTLFLAG_MASKED,
    0, 0, sysctl_uke_pen_frame, "S,UkePenFrame", "Uke pen digitizer frame");

static int
sysctl_uke_pen_hover SYSCTL_HANDLER_ARGS
{
    if (!kauth_cred_issuser(kauth_cred_get())) return EPERM;
    struct UkePenHoverReport report;
    if (!req->newptr || req->newlen != sizeof(report)) return EINVAL;
    int error = SYSCTL_IN(req, &report, sizeof(report));
    return error ? error : uke_pen_hover_submit(&report);
}

SYSCTL_PROC(_kern, OID_AUTO, uke_pen_hover,
    CTLTYPE_OPAQUE | CTLFLAG_WR | CTLFLAG_LOCKED | CTLFLAG_MASKED,
    0, 0, sysctl_uke_pen_hover, "S,UkePenHoverReport", "Uke pen hover/stylus position");

static int
sysctl_uke_pen_mode SYSCTL_HANDLER_ARGS
{
    uint32_t mode = uke_pen_mode_get();
    int error = sysctl_handle_int(oidp, &mode, 0, req);
    if (error || !req->newptr) return error;
    if (!kauth_cred_issuser(kauth_cred_get())) return EPERM;
    return uke_pen_mode_set(mode);
}

SYSCTL_PROC(_kern, OID_AUTO, uke_pen_mode,
    CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED,
    0, 0, sysctl_uke_pen_mode, "IU", "Uke Novatek stylus scan mode (0=off, 1=M80p, 2=M81, 3=P81c)");
