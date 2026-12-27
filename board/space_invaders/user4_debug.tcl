# Space Invaders USER4 worker for Windows XSDB. The parent owns the GDB protocol.
# Requests: one command per line. stdout replies start with USER4; diagnostics go to stderr.
# Reset is an explicit startup operation; no image load or debugger memory writes.
set seq {}
set owned 0
set touched_hart 0
set saved_x5 {}
set saved_select {}
set slots [dict create]
set step_dirty 0
set stopped_pc {}

proc scan_inner {seq kind width data capture} {
    set word [expr {$kind | ($width << 1) | ($data << 8)}]
    if {$capture} {
        $seq drshift -integer -capture -state IDLE [expr {$width + 11}] $word
    } else {
        $seq drshift -integer -state IDLE [expr {$width + 11}] $word
    }
    $seq state IDLE 4
}

proc captures {expected} {
    global seq
    set result [$seq run -integer]
    if {[llength $result] != $expected} {error "Unexpected JTAG capture count"}
    return $result
}

proc queue_dmi {addr op data} {
    global seq
    scan_inner $seq 1 41 [expr {($addr << 34) | ($data << 2) | $op}] 0
    scan_inner $seq 1 41 0 1
}

proc decode_dmi {addr raw} {
    set reply [expr {($raw >> 9) & ((1 << 41) - 1)}]
    if {($reply & 3) != 0 || ($reply >> 34) != $addr} {
        error [format "Invalid DMI response at %02x: %011x" $addr $reply]
    }
    return [expr {($reply >> 2) & 0xffffffff}]
}

proc dmi {addr {op 1} {data 0}} {
    global seq
    $seq clear
    queue_dmi $addr $op $data
    return [decode_dmi $addr [lindex [captures 1] 0]]
}

proc preflight {} {
    global seq owned
    $seq irshift -integer -state IDLE 6 0x09
    $seq drshift -integer -capture -state IDLE 32 0
    if {[lindex [captures 1] 0] != 0x13722093} {error "Unexpected FPGA IDCODE"}
    $seq clear
    $seq irshift -integer -state IDLE 6 0x23
    $seq state IDLE 12
    foreach ir {0x10 0x01} {
        scan_inner $seq 0 5 $ir 0
        scan_inner $seq 1 32 0 1
        scan_inner $seq 1 32 0 1
    }
    foreach raw [captures 4] expected {0x71 0x71 1 1} {
        if {(($raw >> 9) & 0xffffffff) != $expected} {error "USER4 preflight failed"}
    }
    $seq clear
    scan_inner $seq 0 5 0x11 0
    $seq run
    set status [dmi 0x11]
    if {[dmi 0x10] != 0} {error "Debug module already active; refusing to take ownership"}
    if {($status & 0x8f) != 0x83} {error "Unexpected DM authentication or version"}
    set owned 1
    dmi 0x10 2 1
    if {[dmi 0x10] != 1} {error "dmactive did not read back"}
    set running [dmi 0x11]
    if {($running & 0x0f8f) != 0x0c83} {error "Expected authenticated running hart"}
    # Check repeated active transactions before any halt request.
    for {set i 0} {$i < 4} {incr i} {
        if {[dmi 0x16] != 0x02000801 || [dmi 0x11] != $running} {error "Unstable active DMI reads"}
    }
}

proc await_status {mask expected label} {
    for {set i 0} {$i < 16} {incr i} {
        set status [dmi 0x11]
        if {($status & $mask) == $expected} {return $status}
    }
    error [format "%s not acknowledged: DMSTATUS=%08x" $label $status]
}

proc halted {} {expr {([dmi 0x11] & 0x0f00) == 0x0300}}

proc halt {} {
    global touched_hart
    set touched_hart 1
    try {
        dmi 0x10 2 0x80000001
        return [await_status 0x0f00 0x0300 halt]
    } finally {
        dmi 0x10 2 1
    }
}

proc reset_halt {} {
    global owned touched_hart slots step_dirty
    if {!$owned || $touched_hart || [dict size $slots] || $step_dirty} {
        error "Reset is allowed only before the first halt of an owned session"
    }
    set touched_hart 1
    try {
        # Assert non-debug system reset with haltreq, then release only reset.
        # The debug module uses external reset, so it can hold haltreq here.
        dmi 0x10 2 0x80000003
        await_status 0x01000000 0x01000000 reset-assert
        dmi 0x10 2 0x80000001
        await_status 0x01003f00 0x00000300 reset-halt
    } finally {
        # Deassert both requests even if reset-halt fails.
        dmi 0x10 2 1
    }
    set pc [csr_read 0x7b1]
    set cause [expr {([csr_read 0x7b0] >> 6) & 7}]
    # The current Space Invaders ROM starts at 0; require an early startup stop.
    if {$cause != 3 || $pc >= 0x30 || ($pc & 1)} {
        error [format "Reset did not halt in startup: DPC=%08x cause=%d" $pc $cause]
    }
    return [format "%08x %d" $pc $cause]
}

proc abstract {command} {
    if {[dmi 0x16] != 0x02000801} {error "Abstract command interface not idle and clean"}
    dmi 0x17 2 $command
    for {set i 0} {$i < 16} {incr i} {
        set status [dmi 0x16]
        if {($status & ~0x1700) != 0x02000801} {error "Invalid ABSTRACTCS response"}
        if {($status & 0x1000) == 0} {
            if {$status & 0x700} {error [format "Abstract command failed: %08x" $status]}
            return
        }
    }
    error "Abstract command timed out"
}

proc reg_read {reg} {
    abstract [expr {0x00221000 | $reg}]
    return [dmi 0x04]
}

# Only batch read-only GPR transfers on a halted hart. Each transfer still
# has its own ABSTRACTCS check and all three address echoes are validated.
proc batched_gprs {} {
    global seq
    if {![halted] || [dmi 0x16] != 0x02000801} {error "Hart or abstract interface not ready"}
    set regs {00000000}
    for {set first 1} {$first < 32} {incr first 8} {
        set end [expr {min(32, $first + 8)}]
        $seq clear
        for {set i $first} {$i < $end} {incr i} {
            queue_dmi 0x17 2 [expr {0x00221000 | $i}]
            queue_dmi 0x16 1 0
            queue_dmi 0x04 1 0
        }
        foreach {cmd status data} [captures [expr {3 * ($end - $first)}]] {
            decode_dmi 0x17 $cmd
            if {[decode_dmi 0x16 $status] != 0x02000801} {error "Batch transfer busy or failed"}
            lappend regs [format %08x [decode_dmi 0x04 $data]]
        }
    }
    return $regs
}

set batch_mode verify
proc read_gprs {} {
    global batch_mode
    if {$batch_mode ne "off"} {
        if {[catch {batched_gprs} fast]} {
            set batch_mode off
            puts stderr "GPR batch disabled: $fast"
            if {![halted] || [dmi 0x16] != 0x02000801} {error "Cannot safely retry GPR read"}
        } elseif {$batch_mode eq "on"} {
            return $fast
        }
    }
    set regs {00000000}
    for {set i 1} {$i < 32} {incr i} {lappend regs [format %08x [reg_read $i]]}
    if {$batch_mode eq "verify"} {
        set batch_mode [expr {$fast eq $regs ? "on" : "off"}]
        puts stderr "GPR batch after comparison: $batch_mode"
    }
    return $regs
}

proc reg_write {reg value} {
    dmi 0x04 2 $value
    abstract [expr {0x00231000 | $reg}]
}

proc exec_buffer {inst} {
    dmi 0x20 2 $inst
    dmi 0x21 2 0x00000013
    abstract 0x00240000
}

proc restore_x5 {} {
    global saved_x5
    if {$saved_x5 eq {}} {return}
    dmi 0x16 2 0x700
    reg_write 5 $saved_x5
    if {[reg_read 5] != $saved_x5} {error "x5 restoration did not read back"}
    set saved_x5 {}
}

proc with_x5 {body} {
    global saved_x5
    if {$saved_x5 ne {}} {error "Pending x5 recovery"}
    set saved_x5 [reg_read 5]
    try {uplevel 1 $body} finally {restore_x5}
}

proc csr_read {csr} {
    with_x5 {
        exec_buffer [expr {($csr << 20) | 0x22f3}]
        reg_read 5
    }
}

proc csr_write {csr value} {
    with_x5 {
        reg_write 5 $value
        exec_buffer [expr {($csr << 20) | 0x29073}]
    }
}

proc sequential_words {first end} {
    set words {}
    for {set p $first} {$p < $end} {incr p 4} {
        reg_write 5 $p
        exec_buffer 0x0002a283
        lappend words [reg_read 5]
    }
    return $words
}

# Called inside with_x5, only for validated on-chip memory ranges. The DM
# transfers DATA0 to x5 before executing the load (postexec), then the next
# command copies x5 back to DATA0. Keep the batch within 24 DMI requests.
proc batch_words {first end} {
    global seq
    if {![halted] || [dmi 0x16] != 0x02000801} {error "Cannot start memory batch"}
    dmi 0x20 2 0x0002a283
    dmi 0x21 2 0x00000013
    set words {}
    for {set base $first} {$base < $end} {incr base 16} {
        $seq clear
        set n 0
        for {set p $base} {$p < min($base+16,$end)} {incr p 4} {
            queue_dmi 0x04 2 $p
            queue_dmi 0x17 2 0x00271005
            queue_dmi 0x16 1 0
            queue_dmi 0x17 2 0x00221005
            queue_dmi 0x16 1 0
            queue_dmi 0x04 1 0
            incr n
        }
        foreach {addr load s1 read s2 data} [captures [expr {6*$n}]] {
            decode_dmi 0x04 $addr
            decode_dmi 0x17 $load
            decode_dmi 0x17 $read
            if {[decode_dmi 0x16 $s1] != 0x02000801 || [decode_dmi 0x16 $s2] != 0x02000801} {
                error "Memory batch busy or failed"
            }
            lappend words [decode_dmi 0x04 $data]
        }
    }
    return $words
}

set memory_batch verify
proc read_words {first end} {
    global memory_batch batch_mode
    if {$batch_mode eq "off" || $memory_batch eq "off" || $end-$first <= 4} {
        return [sequential_words $first $end]
    }
    if {[catch {batch_words $first $end} fast]} {
        set memory_batch off
        puts stderr "Memory batch disabled: $fast"
        if {![halted] || [dmi 0x16] != 0x02000801} {error "Cannot safely retry memory read"}
    } elseif {$memory_batch eq "on"} {
        return $fast
    }
    set reference [sequential_words $first $end]
    if {$memory_batch eq "verify"} {
        set memory_batch [expr {$fast eq $reference ? "on" : "off"}]
        puts stderr "Memory batch after comparison: $memory_batch"
    }
    return $reference
}

proc read_mem {addr count} {
    # Only on-chip IMEM and DMEM; never allow debug ROM, MMIO, or external buses.
    if {$count < 1 || $count > 256 || $addr < 0 || !(
        $addr + $count <= 0x20000 ||
        ($addr >= 0x80000000 && $addr + $count <= 0x80008000))} {error "Memory range is not allowed"}
    set bytes {}
    with_x5 {
        set p [expr {$addr & ~3}]
        foreach word [read_words $p [expr {$addr+$count}]] {
            for {set b 0} {$b < 4} {incr b} {
                if {$p + $b >= $addr && $p + $b < $addr + $count} {
                    append bytes [format %02x [expr {($word >> (8 * $b)) & 255}]]
                }
            }
            incr p 4
        }
    }
    return $bytes
}

proc select_slot {slot} {
    csr_write 0x7a0 $slot
    if {[csr_read 0x7a0] != $slot} {error "TSELECT did not read back"}
}

proc restore_select {} {
    global saved_select
    if {$saved_select ne {}} {
        select_slot $saved_select
        set saved_select {}
    }
}

proc break_add {addr} {
    global saved_select slots
    if {$addr < 0 || $addr >= 0x20000 || ($addr & 1)} {error "Invalid IMEM execution breakpoint"}
    dict for {slot state} $slots {
        if {[lindex $state 2] == $addr} {return}
    }
    set saved_select [csr_read 0x7a0]
    try {
        for {set slot 0} {$slot < 2} {incr slot} {
            if {[dict exists $slots $slot]} {continue}
            select_slot $slot
            set cfg [csr_read 0x7a1]
            # Avoid occupied slots and sticky hit state we cannot recreate.
            if {($cfg >> 28) != 6 || ($cfg & 0x02400007)} {continue}
            set old_addr [csr_read 0x7a2]
            dict set slots $slot [list $cfg $old_addr $addr]
            csr_write 0x7a2 $addr
            csr_write 0x7a1 [expr {$cfg | 4}]
            if {[csr_read 0x7a2] != $addr || [csr_read 0x7a1] != ($cfg | 4)} {
                error "Execution trigger did not read back"
            }
            return
        }
        return -code error -errorcode USER4_NO_SLOT "No unused hardware trigger"
    } finally {restore_select}
}

proc restore_slot {slot} {
    global slots
    lassign [dict get $slots $slot] cfg old_addr addr
    select_slot $slot
    csr_write 0x7a1 $cfg
    csr_write 0x7a2 $old_addr
    if {[csr_read 0x7a1] != $cfg || [csr_read 0x7a2] != $old_addr} {error "Trigger restoration did not read back"}
    dict unset slots $slot
}

proc break_remove {addr} {
    global slots saved_select
    dict for {slot state} $slots {
        if {[lindex $state 2] != $addr} {continue}
        set saved_select [csr_read 0x7a0]
        try {restore_slot $slot} finally {restore_select}
        return
    }
}

proc step_bit {enable} {
    exec_buffer [expr {$enable ? 0x7b026073 : 0x7b027073}]
    if {!!([csr_read 0x7b0] & 4) != $enable} {error "DCSR.step did not read back"}
}

proc resume {mode} {
    global step_dirty stopped_pc
    if {$mode ni {run step}} {error "Unknown resume mode"}
    if {![halted]} {error "Hart is not halted"}
    if {[csr_read 0x7b0] & 4} {error "Unexpected initial DCSR.step"}
    if {$mode eq "step"} {
        set step_dirty 1
        step_bit 1
    }
    try {
        set stopped_pc {}
        dmi 0x10 2 0x40000001
        return [await_status 0x30000 0x30000 resume]
    } finally {
        dmi 0x10 2 1
    }
}

proc stop_info {} {
    global step_dirty stopped_pc
    if {![halted]} {return running}
    # Both CSRs belong to the same halt. Save and restore x5 only once.
    with_x5 {
        exec_buffer 0x7b0022f3
        set dcsr [reg_read 5]
        exec_buffer 0x7b1022f3
        set pc [reg_read 5]
    }
    if {$step_dirty} {
        step_bit 0
        set step_dirty 0
    }
    set stopped_pc $pc
    return [format "%08x %d" $pc [expr {($dcsr >> 6) & 7}]]
}

proc cleanup {} {
    global owned touched_hart saved_x5 saved_select slots step_dirty
    if {!$owned} {return not-owned}
    if {$touched_hart} {
        if {$saved_x5 ne {} || $saved_select ne {} || [dict size $slots] || $step_dirty} {
            if {![halted]} {halt}
            dmi 0x16 2 0x700
            restore_x5
            if {[dict size $slots] && $saved_select eq {}} {set saved_select [csr_read 0x7a0]}
            foreach slot [dict keys $slots] {restore_slot $slot}
            restore_select
            if {$step_dirty} {step_bit 0; set step_dirty 0}
        }
        if {[halted]} {resume run}
        dmi 0x10 2 1
        set status [await_status 0x0f00 0x0c00 cleanup-running]
    } else {
        set status [dmi 0x11]
    }
    dmi 0x10 2 0
    if {[dmi 0x10] != 0} {error "DM deactivation did not read back"}
    set owned 0
    if {$touched_hart} {return [format "resumed %08x" $status]}
    return untouched
}

proc dispatch {line} {
    set fields [split [string trim $line]]
    set op [lindex $fields 0]
    set args [lrange $fields 1 end]
    switch -- $op {
        halt - reset_halt - status - registers {
            if {[llength $args]} {error "Unexpected argument"}
        }
        mem - add - remove {
            if {[llength $args] != ($op eq "mem" ? 2 : 1)} {error "Incorrect argument count"}
            foreach arg $args {
                if {![regexp {^0x[0-9a-fA-F]{1,8}$} $arg]} {error "Expected a 32-bit hexadecimal argument"}
            }
        }
        resume {
            if {[llength $args] != 1} {error "Incorrect argument count"}
        }
        default {error "Unsupported worker command"}
    }
    switch -- $op {
        halt {halt; return [stop_info]}
        reset_halt {return [reset_halt]}
        status {return [stop_info]}
        registers {
            global stopped_pc
            set regs [read_gprs]
            # The bridge never writes DPC. Reuse the stop snapshot until resume.
            if {$stopped_pc eq {}} {set stopped_pc [csr_read 0x7b1]}
            lappend regs [format %08x $stopped_pc]
            return $regs
        }
        mem {return [read_mem {*}$args]}
        add {break_add {*}$args; return {}}
        remove {break_remove {*}$args; return {}}
        resume {resume {*}$args; return {}}
    }
}

proc reply {kind {data {}}} {
    puts "USER4 $kind [string map [list \r { } \n { }] $data]"
    flush stdout
}

if {[info exists argv] && $argv eq {--syntax-check}} {return}

set locked 0
set saved_frequency {}
set connected 0
set cleanup_result {}
# The live GPIO benchmark was faster at 1 MHz than at 250 kHz or 3 MHz.
# Keep 250 kHz available as an explicit fallback via USER4_TCK_HZ.
set requested_frequency 1000000
if {[info exists ::env(USER4_TCK_HZ)]} {
    set requested_frequency $::env(USER4_TCK_HZ)
    if {$requested_frequency ni {250000 1000000 3000000}} {error "Unsupported USER4_TCK_HZ"}
}
try {
    connect
    set connected 1
    jtag targets -set -filter {name == "xc7z010"}
    jtag lock 5000
    set locked 1
    set frequency [jtag frequency]
    if {![string is integer -strict $frequency] || $frequency <= 0} {error "Cannot save JTAG frequency"}
    set saved_frequency $frequency
    jtag frequency $requested_frequency
    if {[jtag frequency] != $requested_frequency} {error "JTAG did not select $requested_frequency Hz"}
    puts stderr "USER4_TCK_HZ=$requested_frequency"
    set seq [jtag sequence]
    preflight
    reply READY
    while {[gets stdin line] >= 0 && [string trim $line] ne "quit"} {
        if {[catch {dispatch $line} result options]} {
            if {[dict get $options -errorcode] eq "USER4_NO_SLOT"} {
                reply NO_SLOT $result
                continue
            }
            reply ERROR $result
            break
        }
        reply OK $result
    }
} on error {message options} {
    reply ERROR $message
} finally {
    if {[catch {cleanup} cleanup_result]} {
        reply CLEANUP_ERROR $cleanup_result
    } else {
        reply CLEANUP $cleanup_result
    }
    if {$seq ne {}} {
        if {[catch {
            $seq clear
            $seq irshift -integer -state IDLE 6 0x09
            $seq run
        } problem]} {reply RELEASE_ERROR $problem}
        if {[catch {$seq delete} problem]} {reply RELEASE_ERROR $problem}
    }
    if {$saved_frequency ne {} && [catch {jtag frequency $saved_frequency} problem]} {reply RELEASE_ERROR $problem}
    if {$locked && [catch {jtag unlock} problem]} {reply RELEASE_ERROR $problem}
    if {$connected && [catch {disconnect} problem]} {reply RELEASE_ERROR $problem}
    reply CLOSED
}
