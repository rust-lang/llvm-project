# REQUIRES: x86
# UNSUPPORTED: system-windows

# RUN: rm -rf %t && split-file %s %t && cd %t
# RUN: llvm-mc -filetype=obj -triple=x86_64 a.s -o a.o

## With --gc-sections, --export-dynamic-live-symbol{,-list} exports matched
## live non-local defined symbols without retaining dead sections as GC roots.
# RUN: ld.lld -pie --gc-sections --export-dynamic-live-symbol 'ty_meta::*' a.o -o out.glob
# RUN: llvm-readelf --dyn-syms out.glob | FileCheck --check-prefix=GC-DYN %s
# RUN: llvm-readelf --syms out.glob | FileCheck --check-prefix=GC-SYM %s

# RUN: ld.lld -pie --gc-sections --export-dynamic-live-symbol-list=live.list a.o -o out.list
# RUN: llvm-readelf --dyn-syms out.list | FileCheck --check-prefix=GC-DYN %s
# RUN: llvm-readelf --syms out.list | FileCheck --check-prefix=GC-SYM %s

# GC-DYN-NOT: ty_meta::dead
# GC-DYN-NOT: ty_meta::hidden_live
# GC-DYN:     OBJECT GLOBAL DEFAULT {{[0-9]+}} ty_meta::live{{$}}
# GC-DYN-NOT: ty_meta::dead
# GC-DYN-NOT: ty_meta::hidden_live

# GC-SYM-NOT: dead_fn
# GC-SYM-NOT: ty_meta::dead
# GC-SYM:     OBJECT LOCAL HIDDEN {{[0-9]+}} ty_meta::hidden_live{{$}}

## Without --gc-sections, all non-local matched definitions remain live and are exported.
# RUN: ld.lld -pie --export-dynamic-live-symbol-list=live.list a.o -o out.nogc
# RUN: llvm-readelf --dyn-syms out.nogc | FileCheck --check-prefix=NOGC-DYN %s

# NOGC-DYN: OBJECT GLOBAL DEFAULT {{[0-9]+}} ty_meta::live{{$}}
# NOGC-DYN: OBJECT GLOBAL DEFAULT {{[0-9]+}} ty_meta::dead{{$}}

## Escaped literal selectors match exact symbols and ignore dead ones under --gc-sections.
# RUN: ld.lld -pie --gc-sections \
# RUN:   --export-dynamic-live-symbol 'itab::struct\ \{\ X\ \[\]int\ \}' \
# RUN:   --export-dynamic-live-symbol 'itab::struct\ \{\ Dead\ \[\]int\ \}' \
# RUN:   a.o -o out.escaped
# RUN: llvm-readelf --dyn-syms out.escaped | FileCheck --check-prefix=ESC-DYN %s
# RUN: llvm-readelf --syms out.escaped | FileCheck --check-prefix=ESC-SYM %s

# ESC-DYN:     OBJECT GLOBAL DEFAULT {{[0-9]+}} itab::struct { X []int }{{$}}
# ESC-DYN-NOT: itab::struct { Dead []int }
# ESC-SYM-NOT: itab::struct { Dead []int }

#--- a.s
.section .text._start,"ax",@progbits
.global _start
_start:
  movq "ty_meta::live"@GOTPCREL(%rip), %rax
  movq "ty_meta::hidden_live"@GOTPCREL(%rip), %rcx
  movq "itab::struct { X []int }"@GOTPCREL(%rip), %rdx
  ret

.section .text.live_fn,"ax",@progbits
.global live_fn
.type live_fn, @function
live_fn:
  ret

.section .text.dead_fn,"ax",@progbits
.global dead_fn
.type dead_fn, @function
dead_fn:
  ret

.section .data.rel.ro.ty_live,"aw",@progbits
.global "ty_meta::live"
.type "ty_meta::live", @object
"ty_meta::live":
  .quad live_fn

.section .data.rel.ro.ty_dead,"aw",@progbits
.global "ty_meta::dead"
.type "ty_meta::dead", @object
"ty_meta::dead":
  .quad dead_fn

.section .data.rel.ro.ty_hidden_live,"aw",@progbits
.global "ty_meta::hidden_live"
.hidden "ty_meta::hidden_live"
.type "ty_meta::hidden_live", @object
"ty_meta::hidden_live":
  .quad live_fn

.section .data.rel.ro.itab_live,"aw",@progbits
.global "itab::struct { X []int }"
.type "itab::struct { X []int }", @object
"itab::struct { X []int }":
  .quad live_fn

.section .data.rel.ro.itab_dead,"aw",@progbits
.global "itab::struct { Dead []int }"
.type "itab::struct { Dead []int }", @object
"itab::struct { Dead []int }":
  .quad dead_fn

#--- live.list
{
  ty_meta::*;
};
