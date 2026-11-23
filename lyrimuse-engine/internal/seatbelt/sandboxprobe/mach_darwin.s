//go:build darwin

#include "textflag.h"

TEXT probe_bootstrap_look_up_trampoline<>(SB),NOSPLIT,$0-0
	JMP	probe_libc_bootstrap_look_up(SB)
GLOBL	·bootstrapLookUpAddr(SB), RODATA, $8
DATA	·bootstrapLookUpAddr(SB)/8, $probe_bootstrap_look_up_trampoline<>(SB)

TEXT probe_task_get_special_port_trampoline<>(SB),NOSPLIT,$0-0
	JMP	probe_libc_task_get_special_port(SB)
GLOBL	·taskGetSpecialPortAddr(SB), RODATA, $8
DATA	·taskGetSpecialPortAddr(SB)/8, $probe_task_get_special_port_trampoline<>(SB)

TEXT probe_task_self_trap_trampoline<>(SB),NOSPLIT,$0-0
	JMP	probe_libc_task_self_trap(SB)
GLOBL	·taskSelfTrapAddr(SB), RODATA, $8
DATA	·taskSelfTrapAddr(SB)/8, $probe_task_self_trap_trampoline<>(SB)
