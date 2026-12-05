    .syntax unified
    .arm
    .globl _start
_start:
    mov r0, sp
    bl c_start
    mov r7, #1     @ exit(r0)
    svc 0
