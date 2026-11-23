//go:build darwin

#include "textflag.h"

TEXT seatbelt_sandbox_init_trampoline<>(SB),NOSPLIT,$0-0
	JMP	seatbelt_libc_sandbox_init(SB)
GLOBL	·sandboxInitAddr(SB), RODATA, $8
DATA	·sandboxInitAddr(SB)/8, $seatbelt_sandbox_init_trampoline<>(SB)

TEXT seatbelt_sandbox_free_error_trampoline<>(SB),NOSPLIT,$0-0
	JMP	seatbelt_libc_sandbox_free_error(SB)
GLOBL	·sandboxFreeErrorAddr(SB), RODATA, $8
DATA	·sandboxFreeErrorAddr(SB)/8, $seatbelt_sandbox_free_error_trampoline<>(SB)

TEXT seatbelt_sandbox_check_trampoline<>(SB),NOSPLIT,$0-0
	JMP	seatbelt_libc_sandbox_check(SB)
GLOBL	·sandboxCheckAddr(SB), RODATA, $8
DATA	·sandboxCheckAddr(SB)/8, $seatbelt_sandbox_check_trampoline<>(SB)

TEXT seatbelt_proc_pid_rusage_trampoline<>(SB),NOSPLIT,$0-0
	JMP	seatbelt_libc_proc_pid_rusage(SB)
GLOBL	·procPidRusageAddr(SB), RODATA, $8
DATA	·procPidRusageAddr(SB)/8, $seatbelt_proc_pid_rusage_trampoline<>(SB)
