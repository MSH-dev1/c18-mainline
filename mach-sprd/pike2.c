// SPDX-License-Identifier: GPL-2.0
/*
 * Spreadtrum SC7731E ("pike2") machine.
 *
 * The SC7730 machine in sc7730.c matches "sprd,sc7730" and starts the
 * CoreSight system counter and sets CNTFRQ itself. The SC7731E board
 * boots under TF-A, which runs that counter, so this machine only has
 * to let the generic code probe the clocks and the architected timer.
 */

#include <asm/mach/arch.h>

static const char *const pike2_dt_compat[] __initconst = {
	"sprd,sc7731e",
	NULL
};

DT_MACHINE_START(SPRD_SC7731E, "Spreadtrum SC7731E")
	.dt_compat	= pike2_dt_compat,
MACHINE_END