// SPDX-License-Identifier: GPL-3.0-or-later
// The simulated A500 with the bench in the processor's place.
//
// rd() and wr() are bus cycles with a 68000's timing, E clock and VPA cycles
// included, so a test sets the chips up as a program would, but without one.
// The class also plays the floppy image and the serial cable, and keeps the
// picture of the last frame.
#pragma once
#include "Va500_sim_top.h"
#include "Va500_sim_top___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <functional>
#include <string>
#include <vector>

class Amiga {
    VerilatedContext ctx_;                                // first, because the model needs it
public:
    static constexpr int WIDTH = 912, HEIGHT = 320;       // 14 MHz pixels, lines
    static constexpr uint32_t CUSTOM = 0xdff000, CIAA = 0xbfe001, CIAB = 0xbfd000;

    Va500_sim_top *t;
    static constexpr size_t RAW_TRACKS = 168 * 16384;
    std::vector<uint8_t> disk;                            // the image in DF0: an ADF or raw tracks
    std::vector<uint8_t> hard_disk;                       // fit_boards() connects it
    int sectors_read = 0, sectors_written = 0;            // of the hard disk
    std::vector<uint16_t> frame = std::vector<uint16_t>(WIDTH * HEIGHT);
    std::vector<uint16_t> last_frame;
    uint64_t clocks = 0;                                  // since the end of reset
    int frames = 0;
    int serial_delay = 0;                                 // clocks from TXD to RXD
    std::function<void()> on_clock;                       // sees the outputs before each edge

    static inline int seed = 1;                           // for registers that have no reset
    // The next machine's chips, 0 for OCS and 1 for ECS, and its chip RAM: 0 for 512 KiB, 1 for 1 MiB, 3 for 2 MiB.
    static inline int agnus = 0, denise = 0, chip_mask = 0;
    static inline bool gayle = false;                     // an A600

    explicit Amiga(bool ntsc = false, bool slow_ram = true)
        : t((ctx_.randReset(2), ctx_.randSeed(seed), new Va500_sim_top{&ctx_})) {
        // Every input, because Verilator starts them with random values too.
        t->clk = 0; t->agnus_type = agnus; t->denise_type = denise; t->chip_mask = chip_mask;
        t->gayle = gayle; t->ide_drive = t->ide_irq_i = 0; t->ntsc = ntsc; t->slow_ram = slow_ram; t->ext_rom = 0;
        t->b_as_n = t->b_uds_n = t->b_lds_n = t->b_rw = t->b_vma_n = 1;
        t->b_addr = 0; t->b_dout = 0; t->b_fc = 5; t->b_e = 0; t->b_reset_out = 0;
        t->fd_disk_in = 0; t->fd_protect = 0; t->fd_raw = 0; t->fd_second = 1; t->fd_ack = 0; t->fd_rdata = 0;
        t->key_valid = 0; t->key_up = 0; t->key_code = 0;
        t->joy0_n = t->joy1_n = 0xf; t->fire0_n = t->fire1_n = t->mid_n = 3;
        t->ser_rxd = 1; t->par_i = 0xff;
        t->fast_ram = 0; t->hd_present = 0; t->hd_sectors = 0; t->hd_done = 0; t->hd_buf_we = 0; t->hd_buf_addr = 0;
        t->hd_buf_wdata = 0;
        for (int i = 0; i < 5 << 18; i++) ram()[i] = 0;
        for (int i = 0; i < 1 << 19; i++) rom()[i] = i;   // each word names its address
        reset();
    }
    ~Amiga() { Verilated::threadContextp(&ctx_); t->final(); delete t; }

    void reset() {
        t->rst = 1;
        for (int i = 0; i < 64; i++) step();
        t->rst = 0;
        for (int i = 0; i < 64; i++) step();
        clocks = 0; frames = 0;
    }

    // Expansion boards: 0, 2, 4 or 8 MB of fast RAM, and a controller if there is a hard disk.
    void fit_boards(int megabytes) {
        t->fast_ram = megabytes == 8 ? 3 : megabytes / 2;
        t->hd_present = !hard_disk.empty(); t->hd_sectors = hard_disk.size() / 512;
        reset();
    }

    // Chip RAM fills the first 2 MiB, slow RAM comes after them.
    uint16_t *ram() { return &t->rootp->a500_sim_top__DOT__ram[0]; }
    uint16_t *rom() { return &t->rootp->a500_sim_top__DOT__rom[0]; }
    uint64_t cck() const { return clocks / 8; }

    // Bus cycles. Addresses are byte addresses.
    uint16_t rd(uint32_t a) { return cycle(a, false, true, true, 0); }
    void wr(uint32_t a, uint16_t v) { cycle(a, true, true, true, v); }
    uint8_t rb(uint32_t a) { const uint16_t v = cycle(a, false, !(a & 1), a & 1, 0); return a & 1 ? v : v >> 8; }
    void wb(uint32_t a, uint8_t v) { cycle(a, true, !(a & 1), a & 1, v * 0x101); }
    // TAS reads and writes in one address strobe.
    uint8_t tas(uint32_t a) { lock_ = true; cycle(a, false, !(a & 1), a & 1, 0); return a & 1 ? read_ : read_ >> 8; }

    uint16_t reg(int offset) { return rd(CUSTOM + offset); }
    void reg(int offset, uint16_t v) { wr(CUSTOM + offset, v); }
    void ptr(int offset, uint32_t v) { reg(offset, v >> 16); reg(offset + 2, v); }

    void idle(int colour_clocks) { for (int i = 0; i < colour_clocks * 8; i++) step(); }
    // Runs until the condition holds, or gives up after so many colour clocks.
    bool until(const std::function<bool()> &done, uint64_t colour_clocks) {
        for (uint64_t end = clocks + colour_clocks * 8; clocks < end; step()) if (done()) return true;
        return false;
    }
    void next_frame() { const int f = frames; while (frames == f) step(); }

    // One 28 MHz clock.
    void step() {
        t->clk = 0; t->eval();
        const bool p = t->o_clk_en_p, n = t->o_clk_en_n, ack = !t->o_dtack_n, vpa = !t->o_vpa_n;
        const uint16_t din = t->o_din;
        if (on_clock) on_clock();
        picture();
        const bool fd = t->fd_req && !t->fd_ack;
        const size_t at = size_t(t->fd_addr) * 2;
        const bool fd_we = t->fd_we;
        const uint16_t fd_w = t->fd_wdata, fd_r = fd && at + 1 < disk.size() ? disk[at] << 8 | disk[at + 1] : 0;
        const bool txd = t->ser_txd, hd = t->hd_req && !t->hd_done, hd_we = t->hd_we;
        const size_t sector = size_t(t->hd_lba) * 512;
        const uint16_t hd_q = t->hd_buf_rdata;
        t->clk = 1; t->eval();
        if (p || n) cpu(p, ack, vpa, din);
        if (fd && fd_we && at + 1 < disk.size()) { disk[at] = fd_w >> 8; disk[at + 1] = fd_w; }
        t->fd_ack = fd; t->fd_rdata = fd_r; t->fd_disk_in = !disk.empty(); t->fd_raw = disk.size() == RAW_TRACKS;
        t->hd_done = t->hd_buf_we = 0;
        if (hd) hard_disk_step(sector, hd_we, hd_q);
        if (serial_delay) {
            wire_.push_back(txd);
            if (int(wire_.size()) > serial_delay) { t->ser_rxd = wire_.front(); wire_.pop_front(); }
        }
        clocks++;
    }

private:
    // One word of a sector per clock, after a pause. A word that the drive gives comes a clock after its address.
    int hd_at_ = -2000;
    void hard_disk_step(size_t sector, bool write, uint16_t q) {
        const int i = hd_at_++;
        if (i < 0) return;
        if (!write && i < 256) {
            t->hd_buf_we = 1; t->hd_buf_addr = i;
            t->hd_buf_wdata = hard_disk[sector + i * 2] << 8 | hard_disk[sector + i * 2 + 1];
        }
        if (write && i < 256) t->hd_buf_addr = i;
        if (write && i >= 2) { hard_disk[sector + i * 2 - 4] = q >> 8; hard_disk[sector + i * 2 - 3] = q; }
        if (i == (write ? 257 : 256)) { t->hd_done = 1; hd_at_ = -2000; (write ? sectors_written : sectors_read)++; }
    }
    std::deque<bool> wire_;
    int last_y_ = 0;

    // The 68000's bus states: S0, S2, S4 and S6 start with a rising CPU clock.
    // TAS has S8 to S11 between its halves.
    int state_ = 0, e_ = 0;
    bool busy_ = false, write_ = false, uds_ = false, lds_ = false, vpa_ = false, lock_ = false;
    uint32_t addr_ = 0;
    uint16_t data_ = 0, read_ = 0;

    uint16_t cycle(uint32_t a, bool write, bool uds, bool lds, uint16_t v) {
        addr_ = a; write_ = write; uds_ = uds; lds_ = lds; data_ = v; busy_ = true;
        for (int i = 0; busy_; i++) {
            if (i > 2000000) { fprintf(stderr, "bus cycle at %06x never ends\n", a); exit(3); }
            step();
        }
        return data_;
    }
    void strobes(bool on) { t->b_uds_n = !(on && uds_); t->b_lds_n = !(on && lds_); }
    void cpu(bool rising, bool ack, bool vpa, uint16_t din) {
        if (busy_) {
            if (!rising)
                switch (state_) {
                case 0: t->b_addr = addr_ >> 1 & 0x7fffff; vpa_ = false; state_ = 1; break;
                case 2: if (write_) t->b_dout = data_; state_ = 3; break;
                case 4:
                    if (ack || (vpa_ && !t->b_vma_n && e_ == 8)) state_ = 5;
                    if (vpa_ && e_ == 3) t->b_vma_n = 0;
                    vpa_ |= vpa;
                    break;
                case 6:
                    if (!write_) data_ = read_ = din;
                    if (!lock_) t->b_as_n = 1;
                    strobes(false); state_ = 7;
                    break;
                case 8: state_ = 9; break;
                case 10: state_ = 11; break;
                }
            else
                switch (state_) {
                case 1: t->b_as_n = 0; if (write_) t->b_rw = 0; else strobes(true); state_ = 2; break;
                case 3: if (write_) strobes(true); state_ = 4; break;
                case 5: state_ = 6; break;
                case 7:
                    t->b_rw = 1; t->b_vma_n = 1; busy_ = lock_; state_ = lock_ ? 8 : 0;
                    break;
                case 9: state_ = 10; break;
                case 11: lock_ = false; write_ = true; data_ |= 0x8080; state_ = 0; break;
                }
        }
        if (!rising) { e_ = e_ == 9 ? 0 : e_ + 1; t->b_e = e_ >= 6; }     // six clocks low, four high
    }

    void picture() {
        const int y = t->video_y;
        if (y < last_y_) { last_frame = frame; frames++; }
        last_y_ = y;
        if (t->phase & 1) frame[(y % HEIGHT) * WIDTH + t->video_x % WIDTH] = t->rgb;
    }
};
