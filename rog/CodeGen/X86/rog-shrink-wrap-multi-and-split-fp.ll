; RUN: llc -O3 -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -verify-cfiinstrs < %s | FileCheck %s

declare rogcc void @panic_helper(i64) #1
declare rogcc i64 @slow_helper(ptr, i64, ptr, i64) #0
declare rogcc i64 @fast_callee(ptr, i64, i32) #0
declare void @use_local(ptr)
declare i32 @__gxx_personality_v0(...)
declare void @cleanup_helper(ptr)

; 1. Multi-point shrink-wrapping with a cold noreturn panic path:
;    Entry and fast-return path must have no prologue/epilogue or CSR pushes,
;    while slow and cold noreturn panic blocks each emit their own prologue.
define rogcc i64 @multi_point_noreturn_panic(ptr %p, i64 %n) #0 {
; CHECK-LABEL: multi_point_noreturn_panic:
; CHECK:       # %bb.0:
; CHECK-NOT:   pushq
; CHECK:       je [[FAST:\.LBB0_[0-9]+]]
; CHECK:       # %slow
; CHECK:       pushq %rbp
; CHECK:       retq
; CHECK:       [[FAST]]: # %fast
; CHECK-NOT:   popq
; CHECK:       movl $42, %eax
; CHECK-NEXT:  retq
; CHECK:       # %panic
; CHECK:       pushq %rbp
; CHECK:       callq panic_helper
entry:
  %is_fast = icmp eq i64 %n, 0
  br i1 %is_fast, label %fast, label %check_panic

fast:
  ret i64 42

check_panic:
  %bad = icmp slt i64 %n, 0
  br i1 %bad, label %panic, label %slow

panic:
  call rogcc void @panic_helper(i64 %n)
  unreachable

slow:
  %r1 = call rogcc i64 @slow_helper(ptr %p, i64 %n, ptr %p, i64 %n)
  %r2 = call rogcc i64 @slow_helper(ptr %p, i64 %r1, ptr %p, i64 %n)
  %sum = add i64 %r1, %r2
  ret i64 %sum
}

; 2. RegAllocGreedy CSR pre-splitting + exact StackAddrOut fixed-point analysis:
;    Fast-path loop reads from incoming pointer argument without touching stack
;    or CSRs; slow path uses CSRs across multiple calls.
define rogcc i64 @csr_presplit_fast_loop(ptr %p, i64 %n, ptr %q, i64 %m) #0 {
; CHECK-LABEL: csr_presplit_fast_loop:
; CHECK:       # %bb.0:
; CHECK-NOT:   pushq
; CHECK-NOT:   subq
; CHECK:       retq
entry:
  %is_single = icmp eq i64 %m, 1
  br i1 %is_single, label %fast_loop_hdr, label %slow

fast_loop_hdr:
  %empty = icmp eq i64 %n, 0
  br i1 %empty, label %fast_ret, label %fast_loop

fast_loop:
  %idx = phi i64 [ 0, %fast_loop_hdr ], [ %next, %fast_loop ]
  %acc = phi i64 [ 0, %fast_loop_hdr ], [ %acc2, %fast_loop ]
  %gep = getelementptr inbounds i8, ptr %p, i64 %idx
  %b = load i8, ptr %gep, align 1
  %bz = zext i8 %b to i64
  %acc2 = add i64 %acc, %bz
  %next = add nuw nsw i64 %idx, 1
  %done = icmp eq i64 %next, %n
  br i1 %done, label %fast_ret, label %fast_loop

fast_ret:
  %res = phi i64 [ 0, %fast_loop_hdr ], [ %acc2, %fast_loop ]
  ret i64 %res

slow:
  %a = call rogcc i64 @slow_helper(ptr %p, i64 %n, ptr %q, i64 %m)
  %b2 = call rogcc i64 @slow_helper(ptr %q, i64 %m, ptr %p, i64 %n)
  %c = add i64 %a, %b2
  %d = add i64 %c, %n
  %e = add i64 %d, %m
  ret i64 %e
}

; 3. Split-FP shrink-wrapping: fast path reads an incoming stack argument
;    (%fixed-stack) and calls a 0-stack-arg callee; slow path needs CSRs and a
;    local stack frame. Entry must emit only FP setup (`pushq %rbp; movq %rsp, %rbp`)
;    and defer CSR pushes and local frame allocation to the slow path.
define rogcc i64 @split_fp_fixed_stack_and_call(
    ptr %p, i64 %n, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7,
    i64 %stack_arg) #0 {
; CHECK-LABEL: split_fp_fixed_stack_and_call:
; CHECK:       # %bb.0:
; CHECK:       pushq %rbp
; CHECK:       movq %rsp, %rbp
; CHECK-NOT:   pushq %r15
; CHECK-NOT:   pushq %r14
; CHECK-NOT:   pushq %r13
; CHECK-NOT:   pushq %r12
; CHECK-NOT:   pushq %rbx
; CHECK-NOT:   subq
; CHECK:       callq fast_callee
; CHECK:       popq %rbp
; CHECK-NEXT:  .cfi_def_cfa %rsp, 8
; CHECK-NEXT:  retq
; CHECK:       # %slow
; CHECK:       pushq %r15
; CHECK:       subq $152, %rsp
entry:
  %buf = alloca [16 x i64], align 16
  %is_fast = icmp eq i64 %stack_arg, 1
  br i1 %is_fast, label %fast, label %slow

fast:
  %v = call rogcc i64 @fast_callee(ptr %p, i64 %n, i32 7)
  ret i64 %v

slow:
  call void @use_local(ptr %buf)
  %r1 = call rogcc i64 @slow_helper(ptr %p, i64 %n, ptr %buf, i64 %a2)
  %r2 = call rogcc i64 @slow_helper(ptr %p, i64 %a3, ptr %buf, i64 %a4)
  %s1 = add i64 %r1, %r2
  %s2 = add i64 %s1, %a5
  %s3 = add i64 %s2, %a6
  %s4 = add i64 %s3, %a7
  ret i64 %s4
}

; 4. Split-FP with a large (>4KB) local stack frame and inline stack probing:
;    Entry emits only FP setup, and the deferred slow-path prologue must still
;    emit inline stack probes (`subq $4096, %rsp` + `movq $0, (%rsp)`).
define rogcc i64 @split_fp_large_frame_inline_probe(
    ptr %p, i64 %n, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7,
    i64 %stack_arg) #0 {
; CHECK-LABEL: split_fp_large_frame_inline_probe:
; CHECK:       # %bb.0:
; CHECK:       pushq %rbp
; CHECK:       movq %rsp, %rbp
; CHECK-NOT:   subq
; CHECK:       callq fast_callee
; CHECK:       popq %rbp
; CHECK-NEXT:  .cfi_def_cfa %rsp, 8
; CHECK-NEXT:  retq
; CHECK:       # %slow
; CHECK:       subq $4096, %rsp
; CHECK-NEXT:  movq $0, (%rsp)
entry:
  %big = alloca [1024 x i64], align 16
  %is_fast = icmp eq i64 %stack_arg, 1
  br i1 %is_fast, label %fast, label %slow

fast:
  %v = call rogcc i64 @fast_callee(ptr %p, i64 %n, i32 7)
  ret i64 %v

slow:
  call void @use_local(ptr %big)
  %r1 = call rogcc i64 @slow_helper(ptr %p, i64 %n, ptr %big, i64 %a2)
  %r2 = call rogcc i64 @slow_helper(ptr %p, i64 %a3, ptr %big, i64 %a4)
  %sum = add i64 %r1, %r2
  ret i64 %sum
}

; 5. Never place a prologue in an EHPad (landingpad):
;    If a fast-path invoke unwinds to a dirty landingpad, PEI would insert
;    prologue instructions before EH_LABEL and unwinding would jump over them.
;    Shrink-wrapping must hoist the save above the invoke (here to Entry).
define rogcc i64 @split_fp_ehpad_never_save(
    ptr %p, i64 %n, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7,
    i64 %stack_arg) #0 personality ptr @__gxx_personality_v0 {
; CHECK-LABEL: split_fp_ehpad_never_save:
; CHECK:       # %bb.0:
; CHECK:       pushq %rbp
; CHECK:       movq %rsp, %rbp
; CHECK:       subq ${{[0-9]+}}, %rsp
; CHECK:       # %lpad
; CHECK-NOT:   pushq
; CHECK-NOT:   subq
; CHECK:       callq cleanup_helper
entry:
  %buf = alloca [16 x i64], align 16
  %v = invoke rogcc i64 @fast_callee(ptr %p, i64 %n, i32 7)
          to label %normal unwind label %lpad

normal:
  ret i64 %v

lpad:
  %lp = landingpad { ptr, i32 }
          catch ptr null
  call void @cleanup_helper(ptr %buf)
  ret i64 %stack_arg
}

attributes #0 = { uwtable "frame-pointer"="all" "probe-stack"="inline-asm" }
attributes #1 = { cold noreturn uwtable "frame-pointer"="all" "probe-stack"="inline-asm" }
