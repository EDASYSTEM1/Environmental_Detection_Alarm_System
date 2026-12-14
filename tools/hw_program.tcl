# Program the volatile FPGA configuration on one connected Nexys A7-100T.
set root_dir [file normalize [file join [file dirname [info script]] ..]]
set bit_file [file join $root_dir bitstream top.bit]
if {![file isfile $bit_file]} {
    error "Missing $bit_file. Run scripts/build_bitstream.tcl to build it."
}

open_hw_manager
connect_hw_server
set targets [get_hw_targets -quiet]
if {[llength $targets] != 1} {
    error "Expected one connected JTAG target. Select the board in Hardware Manager if several cables are connected."
}
open_hw_target [lindex $targets 0]
set devices [get_hw_devices -quiet -filter {PART == xc7a100t}]
if {[llength $devices] != 1} {
    error "Expected one XC7A100T on the selected JTAG target. Found: [get_hw_devices -quiet]"
}

set dev [lindex $devices 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev
set_property PROGRAM.FILE $bit_file $dev
program_hw_devices $dev
refresh_hw_device -update_hw_probes false $dev

set done [get_property REGISTER.IR.BIT5_DONE $dev]
set crc_error [get_property REGISTER.CONFIG_STATUS.BIT00_CRC_ERROR $dev]
puts "Config status for $dev: DONE=$done CRC_ERROR=$crc_error"
if {$done ne "1" || $crc_error ne "0"} {
    error "FPGA configuration verification failed."
}
close_hw_target
disconnect_hw_server
close_hw_manager
puts "PROGRAM_OK"
