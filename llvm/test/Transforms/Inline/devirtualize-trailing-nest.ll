; RUN: opt -passes=inline -S < %s | FileCheck %s

@plain_closure = constant { ptr } { ptr @plain_callee }

define internal i64 @plain_callee(i64 %x) {
entry:
  %r = add i64 %x, 7
  ret i64 %r
}

define internal i64 @invoke_slot(ptr %slot, i64 %x) {
entry:
  %ctx = load ptr, ptr %slot
  %fp = load ptr, ptr %ctx
  %rv = call i64 %fp(i64 %x, ptr nest %ctx)
  ret i64 %rv
}

; After @invoke_slot is inlined into @caller, Inliner calls tryPromoteCall on
; the indirect call with a trailing `nest` parameter. promoteCall rebuilds the
; call without the trailing `nest` arg and erases the original CallBase;
; Inliner must update its worklist pointer to the promoted call (no UAF) and
; inline @plain_callee.
; CHECK-LABEL: define i64 @caller(i64 %x)
; CHECK-NOT: call i64
; CHECK: %[[R:.*]] = add i64 %x, 7
; CHECK: ret i64 %[[R]]
define i64 @caller(i64 %x) {
entry:
  %slot = alloca ptr
  store ptr @plain_closure, ptr %slot
  %rv = call i64 @invoke_slot(ptr %slot, i64 %x)
  ret i64 %rv
}
