# SPDX-License-Identifier: GPL-3.0-or-later
# The Amiga 500 as a Platform Designer component. Its interfaces are those of
# FES's Atari ST (fes_de25_atari_st_standard_hw.tcl) for the same shell, with
# stereo sound.
package require -exact qsys 20.1
set_module_property NAME fes_de25_amiga_standard
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "FES DE25 standard Amiga 500"
set_module_property GROUP FES
set_module_property AUTHOR FES
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE false
add_parameter BUILD_ID STD_LOGIC_VECTOR 0x0
set_parameter_property BUILD_ID WIDTH 128
set_parameter_property BUILD_ID HDL_PARAMETER true
set_parameter_property BUILD_ID AFFECTS_GENERATION false
add_fileset QUARTUS_SYNTH QUARTUS_SYNTH
set_fileset_property QUARTUS_SYNTH TOP_LEVEL fes_de25_amiga_standard
add_fileset_file fes_de25_amiga_standard.sv SYSTEM_VERILOG PATH fes_de25_amiga_standard.sv TOP_LEVEL_FILE
foreach file {fes_de25_computer_transport.v fes_gp_crossing.v
    fes_de25_hps_window_capture.v fes_de25_hps_window_control.v fes_hps_ddr_guard.v
    fes_de25_raw_capture_dyn.v fes_de25_pcm_capture.v
    fes_de25_min_scanout.v fes_display_cdc.v fes_pll_reconfig_hvio.v} {
    add_fileset_file $file VERILOG PATH $file
}
# The shared mailbox and display use SystemVerilog under a .v name. In the
# Amiga's own files, a package comes before the files that use it.
foreach file {fes_firmware_upload.v fes_computer_mailbox.v fes_machine_model.sv fes_de25_min_session_display.v fes_menu_control.v
    m68000_pkg.sv m68000_ucode.sv m68000_decode.sv m68000_alu.sv m68000_muldiv.sv m68000_bus.sv m68000.sv
    m68020_pkg.sv m68020_decode.sv m68020_alu.sv m68020_muldiv.sv m68020_bus.sv m68020_fetch.sv m68030_clocks.sv
    m68030_ram.sv m68030_mmu.sv m68030_bus.sv m680x0.sv m68020.sv m68030.sv
    m68882_rom.sv m68882_engine.sv m68882.sv
    fast68k_pkg.sv fast68k_ram.sv fast68k_fpa.sv fast68k_fpu.sv
    fast68k_front.sv fast68k_decode.sv fast68k_alu.sv fast68k_slow.sv fast68k_mem.sv fast68k_seq.sv fast68k.sv
    amiga_pkg.sv agnus_beam.sv agnus_copper.sv agnus_blitter.sv agnus.sv denise.sv lisa.sv
    paula_audio.sv paula_disk.sv paula.sv cia8520.sv gary.sv gayle.sv a500_keyboard.sv floppy_drive.sv floppy_tracks.sv
    a500_audio.sv a500_machine.sv ata_drive.sv disk_rom.sv zorro.sv
    akiko.sv cd32_drive.sv eeprom_24c08.sv cd32_pad.sv fat_gary.sv a1200_machine.sv a1200_fast_ram.sv a1230_card.sv fast_card.sv gfx_port.sv gfx_board.sv board_sound.sv
    amiga_board_pkg.sv amiga_sdram.sv a1200_sdram.sv a1230_sdram.sv fast_card_sdram.sv amiga_memory_clear.sv amiga_firmware.sv amiga_standard.sv amiga_picture.sv amiga_input.sv amiga_disks.sv
    amiga_disk_link.sv amiga_window.sv amiga_screen.sv amiga_cd_link.sv amiga_cd_unit.sv amiga_save_memory.sv fes_amiga_core.sv} {
    add_fileset_file $file SYSTEM_VERILOG PATH $file
}
foreach file {fes_de25_computer.vh fes_de25_scanout.vh fes_de25_hps_window.vh} {
    add_fileset_file generated/$file VERILOG_INCLUDE PATH generated/$file
}
# Portable shared RTL includes these by basename, so Platform Designer has to put
# them beside that RTL, not in generated/.
foreach file {fes_computer.vh fes_application.vh fes_display_plane.vh fes_firmware_upload.vh
    fes_de25_ata_paged.vh fes_pc386_atapi_cd.vh fes_de25_save_memory.vh} {
    add_fileset_file $file VERILOG_INCLUDE PATH generated/$file
}
foreach {clock port reset reset_port} {clk_sys clk_sys system_reset reset_n pixel_clk pixel_clk pixel_reset pixel_reset_n
        machine_clk machine_clk machine_reset machine_reset_n} {
    add_interface $clock clock sink
    add_interface_port $clock $port clk Input 1
    add_interface $reset reset sink
    set_interface_property $reset associatedClock $clock
    set_interface_property $reset synchronousEdges DEASSERT
    add_interface_port $reset $reset_port reset_n Input 1
}
add_interface reset reset sink
set_interface_property reset associatedClock clk_sys
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset scanout_reset_n reset_n Input 1
foreach {name prefix clock reset bits span} {
    computer computer_ clk_sys system_reset 5 32
    window window_ clk_sys system_reset 6 64
    avs scanout_ clk_sys reset 7 128
} {
    add_interface $name avalon end
    set_interface_property $name associatedClock $clock
    set_interface_property $name associatedReset $reset
    set_interface_property $name explicitAddressSpan $span
    foreach {key value} {addressUnits SYMBOLS bitsPerSymbol 8
        maximumPendingReadTransactions 1 maximumPendingWriteTransactions 1 minimumResponseLatency 1
        readLatency 0 readWaitTime 0 writeWaitTime 0 waitrequestAllowance 0 setupTime 0 holdTime 0
        timingUnits Cycles isMemoryDevice false} {
        set_interface_property $name $key $value
    }
    add_interface_port $name ${prefix}address address Input $bits
    foreach {signal direction width} {read Input 1 write Input 1
        byteenable Input 4 writedata Input 32 readdata Output 32 readdatavalid Output 1
        waitrequest Output 1 writeresponsevalid Output 1 response Output 2} {
        add_interface_port $name ${prefix}${signal} $signal $direction $width
    }
}
add_interface avm avalon start
set_interface_property avm associatedClock clk_sys
set_interface_property avm associatedReset reset
foreach {key value} {addressUnits SYMBOLS bitsPerSymbol 8 burstcountUnits WORDS maximumPendingReadTransactions 16
    waitrequestAllowance 0 linewrapBursts false burstOnBurstBoundariesOnly false doStreamReads false doStreamWrites false} {
    set_interface_property avm $key $value
}
foreach {signal direction width} {address Output 32 burstcount Output 7 read Output 1 byteenable Output 16
    waitrequest Input 1 readdata Input 128 readdatavalid Input 1 response Input 2} {
    add_interface_port avm avm_$signal $signal $direction $width
}
# The master of the window in the host's memory.
add_interface win avalon start
set_interface_property win associatedClock machine_clk
set_interface_property win associatedReset machine_reset
foreach {key value} {addressUnits SYMBOLS bitsPerSymbol 8 burstcountUnits WORDS
    maximumPendingReadTransactions 32 maximumPendingWriteTransactions 16 waitrequestAllowance 0 linewrapBursts false
    burstOnBurstBoundariesOnly false doStreamReads false doStreamWrites false} {
    set_interface_property win $key $value
}
foreach {signal direction width} {address Output 32 burstcount Output 8 read Output 1 write Output 1
    writedata Output 128 byteenable Output 16 waitrequest Input 1 readdata Input 128 readdatavalid Input 1
    writeresponsevalid Input 1 response Input 2} {
    add_interface_port win win_$signal $signal $direction $width
}
add_interface video conduit end
foreach {port role width} {video_rgb rgb 24 video_de de 1 video_hs hs 1 video_vs vs 1} {
    add_interface_port video $port $role Output $width
}
add_interface ready conduit end
add_interface_port ready video_ready export Input 1
add_interface_port ready stream_ready stream_ready Input 1
add_interface clock_fault conduit end
add_interface_port clock_fault clock_fault export Input 1
add_interface audio conduit end
set_interface_property audio associatedClock machine_clk
add_interface_port audio audio_left left Output 16
add_interface_port audio audio_right right Output 16
add_interface_port audio exec_reset reset Output 1
# The board's SDRAM, and the machine's PLL. The top level owns the tri-state of DQ.
add_interface sdram conduit end
set_interface_property sdram associatedClock machine_clk
foreach {port role direction width} {dram_clk clk Output 1 dram_cke cke Output 1 dram_addr addr Output 13
    dram_ba ba Output 2 dram_cs_n cs_n Output 2 dram_dqm dqm Output 2 dram_ras_n ras_n Output 1
    dram_cas_n cas_n Output 1 dram_we_n we_n Output 1 dram_dq_i dq_i Input 16 dram_dq_o dq_o Output 16
    dram_dq_oe dq_oe Output 1 pll_locked pll_locked Input 1 pll_address pll_address Output 9
    pll_read pll_read Output 1 pll_write pll_write Output 1 pll_writedata pll_writedata Output 8
    pll_readdata pll_readdata Input 8} {
    add_interface_port sdram $port $role $direction $width
}
# For a look from outside only.
add_interface observations conduit end
foreach {port direction width} {video Output 28 ui_active Output 1 display_faulted Output 1 display_quiesced Output 1} {
    add_interface_port observations $port $port $direction $width
    set_port_property $port TERMINATION true
}
