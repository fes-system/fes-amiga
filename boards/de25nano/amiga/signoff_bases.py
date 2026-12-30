# SPDX-License-Identifier: GPL-3.0-or-later
"""The Amiga's signoff bases (scanout/machine_findings.py is the engine).

The Amiga's clock crossings are in FES's shared modules: the capture window's control block
(fes_de25_hps_window_control) and the minimal scanout (fes_de25_min_scanout). So these are the bases
that were reviewed for the Atari ST (atari-st/signoff_bases.py), which has the same modules under the
same constraints. The first fits of the A500 and the A1200 (PAL, 5cabfe0, seed 1) match them.

The last four bases are the Amiga's own: advisories about registers in its core.

Each basis names its rows, the amiga-clocks.sdc and clocks_min.sdc lines that bound them, and the
synchroniser or handshake that qualifies them.
"""
import re

from boards.de25nano.scanout.machine_findings import E, PIXEL, nodes, advisory

TABLE = 'boards/de25nano/amiga/signoff_bases.py'
SOURCES = {
    'boards/de25nano/shared-rtl/fes_de25_hps_window_control.v':
        'e908ff30afeec9e1ea0fc51a7c85afe8d8a572b81a1604c1dde09e859ed695bf',
    'boards/de25nano/scanout/fes_de25_min_scanout.v':
        'fdf4fb6ff0914e6f2d8039e32c936111b51b7c9099cb4b0151e3f8ef9e620222',
    'boards/de25nano/scanout/clocks_min.sdc':
        '536df4b2c4d24e82711a08d34d13705996ebc11589eede9a3d5fe2309b988daa',
}
TOGGLE_ASSIGNMENT = ()

SYS = 'pll_inst|iopll_0_outclk0'
MACHINE = 'fes_machine_pll|machine_pll_outclk0'
WINDOW = E + re.escape('window_control|')
MIN_SCANOUT_MEM = E + re.escape('display|memory|')


def bundle_sdc(maximum):
    return (f'    set_net_delay -max {maximum} -from $launches -to $captures',
            f'    set_data_delay {maximum} -from $launches -to $captures',
            f'    set_max_skew {maximum} -from $launches -to $captures',
            f'    set_max_delay {maximum} -from $launches -to $captures',
            '    set_min_delay 0.000 -from $launches -to $captures')


MACHINE_BUNDLE_LIMIT_SDC = (
    'set machine_clock [get_clocks -nowarn {fes_machine_pll|machine_pll_outclk0}]',
    'if {[get_collection_size $machine_clock] != 1} {',
    '    error "DE25 Amiga machine clock is missing or ambiguous"',
    'set machine_period [get_clock_info -period $machine_clock]',
    'set machine_bundle_max_ns [format %.3f [expr {min(10.0, (floor($machine_period * 1000.0) - 1.0) / 1000.0)}]]',
)

WINDOW_BASE_SDC = (
    '    window_base {window_control|base_lo[*] window_control|base_lo[*]~DUPLICATE*} {window_control|base_machine[*]} 20 64 20 32',
    '    window_granted {window_control|granted} {window_control|granted_sync[0]} 1',
    '    set first_d [get_pins -compatibility_mode -nocase "${base}|${head}|d"]',
    '    set_false_path -from $launches -to $first_d',
    *MACHINE_BUNDLE_LIMIT_SDC,
    *bundle_sdc('$machine_bundle_max_ns'),
)
WINDOW_FAULT_SDC = (
    '    window_fault_record {window_control|fault_launch[*]} {window_control|machine_fault[*]} 5 5 5 5',
    '    window_fault_request {window_control|fault_request} {window_control|fault_request_sync[0]} 1',
    '    window_fault_ack {window_control|fault_ack} {window_control|fault_ack_sync[0]} 1',
    '    set first_d [get_pins -compatibility_mode -nocase "${base}|${head}|d"]',
    '    set_false_path -from $launches -to $first_d',
    *MACHINE_BUNDLE_LIMIT_SDC,
    *bundle_sdc('$machine_bundle_max_ns'),
)

WINDOW_BASE = ('Peripheral to machine: the grant base. fes_de25_hps_window_control.v writes base_lo only while '
               'granted is clear (a write while granted answers SLVERR), and sets granted from a separate '
               'command write, so base_lo is still from at least one clk_sys clock (10 ns) before granted '
               'launches until granted is cleared. granted is a level into a two-stage machine-clock '
               'synchroniser (granted_sync, its launch into stage 0 a named false path); the machine side '
               'copies base_lo into base_machine only on the clock where granted_sync[1] is first seen set '
               '(granted_sync[1] && !grant_seen), at least two machine clocks (more than the bundle bound) after '
               'granted reaches stage 0. The bundle paths are bounded to 10 ns or one machine period '
               'rounded down, whichever is shorter. Net and data delay and skew are bounded so the copy '
               'samples a settled base. A fitter copy of a base_lo bit (~DUPLICATE) is '
               'the same register, as the SDC collection says. clk_sys\'s reset clears base_lo and granted '
               'together. The machine-domain reset clears granted_sync and grant_seen even with its clock stopped, '
               'so the old base cannot authorize traffic after a fabric reset.')
WINDOW_FAULT = ('Machine to peripheral: the fault record (port bits and reason). fes_de25_hps_window_control.v '
                'launches it from fault_launch, which copies the held record every machine clock, on the same '
                'machine edge that launches its request toggle (fault_request); the held record changes only '
                'after clk_sys\'s acknowledge (fault_ack) has crossed back through fault_ack_sync. The request '
                'enters a two-stage clk_sys synchroniser (fault_request_sync, its launch into stage 0 a named '
                'false path), and clk_sys copies fault_launch into machine_fault only on the clock where '
                'fault_request_sync[1] differs from fault_request_seen, at least two clk_sys clocks (20 ns) after '
                'the request reaches stage 0. The bundle paths are bounded to 10 ns or one machine period '
                'rounded down, whichever is shorter.')

MIN_SCANOUT_SDC = (
    'set fes_de25_min_scanout_base {soc_inst|subsys_periph|fes_scanout|fes_scanout|display|memory}',
    'source [file join [file dirname [info script]] clocks.sdc]',
)
MIN_SCANOUT_GRAY = ('Dual-clock M20K pixel FIFO pointer crossing in fes_de25_min_scanout.v (clk_sys 100 MHz <-> '
                    'pixel_clk 74.25 MHz): 13-bit Gray-coded write/read pointers change at most one bit per '
                    'source clock and cross two-stage synchronisers (wr_gray_sync0/1, rd_gray_sync0/1). '
                    'clocks_min.sdc cuts launch->stage0 D and bounds total net_delay, data_delay and max_skew '
                    'within 8.000 ns (under one 9.9 ns 100 MHz clock).')
MIN_SCANOUT_CROP = ('Sys to pixel held crop control in fes_de25_min_scanout.v: arm_crop_sys is captured only on '
                    'the clk_sys frame-arm edge that flips frame_arm_toggle_sys, held steady across the '
                    'frame-arm toggle round trip, and sampled into armed_crop_pix two pixel clocks after '
                    'frame_arm_sync reaches stage 2 (before active raster starts). clocks_min.sdc bounds net, '
                    'data, skew and max delay to 9.500 ns.')
MIN_SCANOUT_CROP_SINGLE_PATH = (MIN_SCANOUT_CROP + ' When the fitter leaves arm_crop_sys unduplicated, '
                                'Quartus Pro 26.3 ignores set_max_skew on its one path (Warning 332182) and '
                                'reports the crossing under CDC-50002, not CDC-50102; the net, data and max '
                                'delay bounds still hold it. One rule or the other carries it (#622).')
MIN_SCANOUT_FAULT = ('Pixel to sys held fault-coordinate metadata in fes_de25_min_scanout.v: fault_h_pix, '
                     'fault_v_pix and fault_lane_pix are latched on the first underflow in pixel_clk and stay '
                     'constant while the sticky fault flag is held across the frame_end_toggle_pix synchroniser; '
                     'clk_sys captures *_cap only after frame_end_sync completes two-stage synchronisation. '
                     'clocks_min.sdc bounds net, data, skew and max delay to 9.500 ns.')
MIN_SCANOUT_FRAME_STATUS = (
    'Pixel to sys 1-bit held frame-status flag in fes_de25_min_scanout.v: '
    'frame_started_ok_pix and frame_underflow_pix are updated strictly before toggling '
    'frame_started_toggle_pix or frame_end_toggle_pix, held steady across the toggle '
    'synchroniser round trip, and sampled into *_cap on the clk_sys edge edge-detecting '
    'two-stage synchronisation. clocks_min.sdc bounds frame_start_ok and frame_end_meta '
    'net, data, skew and max delay to 9.500 ns.')

CORE = E + re.escape('core|')
FAST_CPU = CORE + r'a1200\.fast\.card\|cpu\|[^\s;]+'
COPY = r'(?:~DUPLICATE|~_Duplicate(?:_?\d+)?)?'   # a fitter's copy is the same register
TENSION = ('Placement advisory: a register with thousands of timing endpoints, spread over the core. '
           'phase_q is the counter that divides the machine clock into the eight steps of a colour clock '
           '(a500_machine.sv, a1200_machine.sv), and the whole chipset and the processor\'s clock enables '
           'depend on it. left is the 68EC020\'s count of the bytes that a bus cycle still has to move '
           '(m68020_bus.sv), which steers its byte lanes. Both are registers on the machine clock, and so are '
           'their endpoints. The gate requires separately that every clock meets setup, hold, recovery and '
           'removal at every corner; in the first fits the machine clock kept 4.1 ns (A500) and 5.1 ns '
           '(A1200) of setup.')
FAST_TENSION = ('Placement advisory: registers of the fast 680x0 (fes-common/rtl/fast68k) with thousands of timing '
                'endpoints. They decide whether an instruction ends or waits (w.v, w.u.st, w.u.probe and w_x in '
                "fast68k.sv, the data cache's state in fast68k_mem.sv), and so whether every stage before it moves on. "
                'Which of them get a row, and under which name of a copy, changes from fit to fit, so the basis names '
                'the processor and no more, as the one for pcp5\'s does. All its registers and their endpoints are on '
                'the processor clock. The gate requires separately that every clock meets setup, hold, recovery and '
                'removal at every corner; the first three fits kept 0.238 ns or more of setup.')
FAST_PIPELINE = ('Area advisory: Quartus suggests removing one pipeline stage from a register bus of the fast 680x0 (at '
                 '009053e, PAL, d.fall, the address after an instruction in decode, with 5.09 ns of slack in a period of '
                 '5.87 ns). The bus moves with its instruction, so the stage is part of the pipeline; no timing or '
                 'function depends on the hint.')
RESET_AND_ENABLE = ('Lint advisory: a register that fans out to synchronous clears and to clock enables. Synthesis '
                    'maps ordinary synchronous logic onto those pins; no asynchronous reset is involved, which '
                    'the match requires. phase_q[0] is the lowest bit of the colour clock\'s counter. It drives '
                    'the machine clock\'s own registers, so setup and hold cover every pin.')

BASES = (
    {'rule': 'CDC-50001', 'name': 'window-base', 'count': None, 'sdc': WINDOW_BASE_SDC,
     'qualifier': WINDOW_BASE,
     'match': {0: nodes(WINDOW + r'base_lo\[\d+\](?:~DUPLICATE)?'), 1: nodes(WINDOW + r'base_machine\[\d+\]'),
               2: re.escape(SYS), 3: re.escape(MACHINE)}},
    {'rule': 'CDC-50001', 'name': 'window-fault-record', 'count': None, 'sdc': WINDOW_FAULT_SDC,
     'qualifier': WINDOW_FAULT,
     'match': {0: nodes(WINDOW + r'fault_launch\[\d+\]'), 1: nodes(WINDOW + r'machine_fault\[\d+\]'),
               2: re.escape(MACHINE), 3: re.escape(SYS)}},
    # Quartus reports these two status crossings in some fits and treats them as
    # synchronised in others; each is reviewed for 0 or 1 rows while clocks_min.sdc
    # bounds both (Deano, 16-17 Dec 2026; #548).
    {'rule': 'CDC-50001', 'name': 'min-scanout-frame-started-ok', 'count': 1, 'minimum': 0, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_FRAME_STATUS,
     'match': {0: nodes(MIN_SCANOUT_MEM + 'frame_started_ok_pix'),
               1: nodes(MIN_SCANOUT_MEM + 'frame_started_ok_cap'),
               2: re.escape(PIXEL), 3: re.escape(SYS)}},
    {'rule': 'CDC-50001', 'name': 'min-scanout-frame-underflow', 'count': 1, 'minimum': 0, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_FRAME_STATUS,
     'match': {0: nodes(MIN_SCANOUT_MEM + 'frame_underflow_pix'),
               1: nodes(MIN_SCANOUT_MEM + 'frame_underflow_cap'),
               2: re.escape(PIXEL), 3: re.escape(SYS)}},
    {'rule': 'CDC-50008', 'name': 'min-scanout-wr-gray', 'count': 1, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_GRAY,
     'match': {0: nodes(MIN_SCANOUT_MEM + r'wr_gray_sys\[\*\]'),
               1: nodes(MIN_SCANOUT_MEM + r'wr_gray_sync0\[\*\]'),
               2: re.escape(SYS), 3: re.escape(PIXEL), 4: '2'}},
    {'rule': 'CDC-50008', 'name': 'min-scanout-rd-gray', 'count': 1, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_GRAY,
     'match': {0: nodes(MIN_SCANOUT_MEM + r'rd_gray_pix\[\*\]'),
               1: nodes(MIN_SCANOUT_MEM + r'rd_gray_sync0\[\*\]'),
               2: re.escape(PIXEL), 3: re.escape(SYS), 4: '2'}},
    # Quartus Pro reports the crop crossing under CDC-50102 or, in a fit that leaves arm_crop_sys
    # unduplicated, under CDC-50002; each basis admits 0..1 rows (#622, as #614 for CDC-50001).
    {'rule': 'CDC-50102', 'name': 'min-scanout-arm-crop', 'count': 1, 'minimum': 0, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_CROP,
     'match': {0: nodes(MIN_SCANOUT_MEM + 'arm_crop_sys'),
               1: nodes(MIN_SCANOUT_MEM + 'armed_crop_pix'),
               2: re.escape(SYS), 3: re.escape(PIXEL)}},
    {'rule': 'CDC-50002', 'name': 'min-scanout-arm-crop-single-path', 'count': 1, 'minimum': 0,
     'sdc': MIN_SCANOUT_SDC, 'qualifier': MIN_SCANOUT_CROP_SINGLE_PATH,
     'match': {0: nodes(MIN_SCANOUT_MEM + 'arm_crop_sys'),
               1: nodes(MIN_SCANOUT_MEM + 'armed_crop_pix'),
               2: re.escape(SYS), 3: re.escape(PIXEL), 4: re.escape('Asynchronous transfer')}},
    {'rule': 'CDC-50102', 'name': 'min-scanout-fault-h', 'count': 1, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_FAULT,
     'match': {0: nodes(MIN_SCANOUT_MEM + r'fault_h_pix\[\*\]'),
               1: nodes(MIN_SCANOUT_MEM + r'fault_h_cap\[\*\]'),
               2: re.escape(PIXEL), 3: re.escape(SYS)}},
    {'rule': 'CDC-50102', 'name': 'min-scanout-fault-lane', 'count': 1, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_FAULT,
     'match': {0: nodes(MIN_SCANOUT_MEM + r'fault_lane_pix\[\*\]'),
               1: nodes(MIN_SCANOUT_MEM + r'fault_lane_cap\[\*\]'),
               2: re.escape(PIXEL), 3: re.escape(SYS)}},
    {'rule': 'CDC-50102', 'name': 'min-scanout-fault-v', 'count': 1, 'sdc': MIN_SCANOUT_SDC,
     'qualifier': MIN_SCANOUT_FAULT,
     'match': {0: nodes(MIN_SCANOUT_MEM + r'fault_v_pix\[\*\]'),
               1: nodes(MIN_SCANOUT_MEM + r'fault_v_cap\[\*\]'),
               2: re.escape(PIXEL), 3: re.escape(SYS)}},
    advisory('FLP-10000', 'f2sdram-win-cdc-cmd-rsp', 3, nodes(
        r'(?:' + re.escape('soc_inst|subsys_periph|fes_win_cdc|fes_win_cdc|cmd_fifo|') + r'[^ ]+|'
        + re.escape('soc_inst|subsys_periph|fes_win_cdc|fes_win_cdc|rsp_fifo|') + r'[^ ]+)(?:\|[^ ]+)?'),
        'Platform Designer mm_ccb clock-crossing FIFOs for fes_win_cdc.'),
    advisory('TMC-20602', 'colour-clock-and-bus-tension', 0,
             CORE + r'(?:a(?:500|1200)\.machine\|phase_q\[[0-2]\]|a1200\.plain\.cpu\|cpu\|g_020\.bus\|left\[[0-2]\])' + COPY, TENSION),
    advisory('TMC-20602', 'fast-680x0-tension', 0, FAST_CPU, FAST_TENSION),
    advisory('FLP-40006', 'fast-680x0-pipeline', 0, FAST_CPU, FAST_PIPELINE),
    {'rule': 'LNT-30010', 'name': 'synchronous-reset-and-enable', 'count': None, 'sdc': (),
     'qualifier': RESET_AND_ENABLE,
     'match': {0: CORE + r'a(?:500|1200)\.machine\|phase_q\[0\]' + COPY,
               1: '--', 4: '0'}},
)


def toggle_assignment(record: dict) -> tuple[str, ...]:
    """The minimal scanout needs no toggle synchronizer QSF rules."""
    return TOGGLE_ASSIGNMENT


def select_bases(record: dict) -> tuple[dict, ...]:
    """The bases for a build record: the same for both models."""
    return BASES
