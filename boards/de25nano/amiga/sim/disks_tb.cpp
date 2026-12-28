// SPDX-License-Identifier: GPL-3.0-or-later
// The disks' path to the host: random work for the hard disk and both floppies
// at once, beside a capture that writes bursts, on a memory that answers when
// it likes. The bench is the host, with the same rules as fes's runtime, and
// the drives. Machine resets cut into the hard disk's requests.
//
//   disks_tb [--seed N]
#include "Vdisks_top.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <random>
#include <string>
#include <vector>

namespace {
[[noreturn]] void fail(const std::string &what) {
    printf("FAILED: %s\n", what.c_str());
    exit(1);
}
void require(bool ok, const std::string &what) { if (!ok) fail(what); }

uint32_t crc32(const uint8_t *p, size_t n) {
    uint32_t crc = ~0u;
    while (n--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++) crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
    }
    return ~crc;
}

enum { INFO = 16, CONTROL = 17, COMMIT_WORD = 22, DIRTY = 23 };
enum { PREPARE, COMMIT, EJECT, FREEZE, RESUME, SAVED };
enum { BAD_INDEX = 2, BAD_ARGUMENT = 3, BAD_STATE = 4 };
enum { STATE = 5, FLAGS = 6, EPOCH = 7 };
enum { EMPTY = 1, LOADING, READY, VERIFYING };
constexpr uint32_t BASE = 0x90000000, MiB = 1 << 20, ADF = 901120, TRACKS = 5376 * 512;
constexpr uint32_t FLOPPIES = 0x1800000, STRIDE = 4 * MiB, PAGE = 0x8000000, SECTOR = PAGE + 0x1000;
constexpr uint32_t DISK_SECTORS = 4096;
using Sector = std::array<uint8_t, 512>;

class Bench {
public:
    Vdisks_top t;
    std::mt19937 random;
    uint64_t clocks = 0;
    std::map<uint32_t, std::vector<uint8_t>> pages;                 // the window, 4 KiB at a time
    std::vector<Sector> image = std::vector<Sector>(DISK_SECTORS);  // the host's hard disk
    std::vector<uint8_t> floppy[2];                                 // what the drives should see
    // Work.
    double hard_rate = 0, drive_rate[2] = {0, 0}, capture_rate = 0, reset_rate = 0;
    unsigned reads = 0, writes = 0, refused = 0, dropped = 0, words[2] = {0, 0}, bursts = 0;
    bool freeze_hard = false;

    explicit Bench(int seed) : random(seed) {
        for (auto &s : image) for (auto &b : s) b = random();
        t.clk = 0; t.reset_n = 0; t.request = 0; t.held = 1; t.grant_valid = 0; t.grant_base = BASE;
        t.hard_fenced = 0; t.writing = 0; t.disk_req = t.drive_req = 0; t.cap_write = 0;
        t.win_waitrequest = t.win_readdatavalid = t.win_writeresponsevalid = 0;
        t.eval();
        run(4);
        t.reset_n = 1;
        run(4);
    }
    unsigned pick(unsigned n) { return random() % n; }
    bool chance(double p) { return random() < p * 4294967296.0; }
    uint8_t &at(uint32_t address) {
        auto &page = pages[address >> 12];
        if (page.empty()) page.resize(4096);
        return page[address & 4095];
    }
    uint32_t word(uint32_t address) { uint32_t v = 0; for (int i = 3; i >= 0; i--) v = v << 8 | at(address + i); return v; }

    void run(int n) { while (n--) clock(); }

    // The host's requests.
    uint32_t request(int opcode, int index, uint32_t argument, int patience = 3000000) {
        t.request = 1; t.opcode = opcode; t.index = index; t.argument = argument;
        for (int i = 0; !answered_; i++) { require(i < patience, "no answer to " + name(opcode, index, argument)); clock(); }
        t.request = answered_ = 0;
        run(1 + pick(20));
        return answer_;
    }
    static std::string name(int opcode, int index, uint32_t argument) {
        return "request " + std::to_string(opcode) + ", " + std::to_string(index) + ", " + std::to_string(argument);
    }
    uint32_t ask(int opcode, int index, uint32_t argument = 0) {
        const uint32_t v = request(opcode, index, argument);
        require(!(v >> 16), name(opcode, index, argument) + " gets error " + std::to_string(v & 0xffff));
        return v;
    }
    void refuses(int error, int opcode, int index, uint32_t argument) {
        const uint32_t v = request(opcode, index, argument);
        require(v == (0x10000u | error), name(opcode, index, argument) + " answers " + std::to_string(v) + ", not error " +
                                             std::to_string(error));
    }
    uint32_t info(int unit, int field) { return ask(INFO, unit * 8 + field); }
    int wait_verified(int unit) {
        for (int i = 0; info(unit, STATE) == VERIFYING; i++) { require(i < 400000, "a disk is never verified"); run(100); }
        return info(unit, STATE);
    }
    void stage(int unit, std::vector<uint32_t> v) { for (int i = 0; i < 8; i++) ask(COMMIT_WORD, unit * 8 + i, v[i]); }

    void insert_hard_disk() {
        // As fes's runtime does: the server clears its page before the core commits.
        ask(CONTROL, 0, PREPARE);
        for (int i = 0; i < 0x2000; i++) at(PAGE + i) = 0;
        last_number_ = 0; copy_ = -1; serving_ = true;               // a new server, which knows of nothing before
        stage(0, {DISK_SECTORS, 0, 128, 1, 32, 0, 0, 1});
        at(PAGE + 5) = 77;                                          // must be gone after Commit
        ask(CONTROL, 0, COMMIT);
        require(wait_verified(0) == READY, "the hard disk is not ready");
        require(word(PAGE + 4) == 0, "Commit should clear the request");
        require(t.present & 1, "the drive is missing");
        require(t.sectors == DISK_SECTORS && t.cylinders == 128 && t.heads == 1 && t.spt == 32, "wrong geometry");
    }
    int insert_floppy(int k, bool protect, bool damaged, bool raw = false) {
        ask(CONTROL, 1 + k, PREPARE);
        require(!(t.present >> (1 + k) & 1), "Prepare should empty the drive");
        const uint32_t size = raw ? TRACKS : ADF;
        floppy[k].resize(size);
        for (uint32_t i = 0; i < size; i++) at(FLOPPIES + k * STRIDE + i) = floppy[k][i] = random();
        const uint32_t crc = crc32(floppy[k].data(), size) ^ (damaged ? 0x40000 : 0);
        stage(1 + k, {size / 512, 0, raw ? 84u : 80u, 2, raw ? 32u : 11u, crc & 0xffff, crc >> 16, protect});
        ask(CONTROL, 1 + k, COMMIT);
        return wait_verified(1 + k);
    }
    void clock() {
        t.eval();
        // What the rising edge takes.
        const bool cap_taken = t.cap_write && !t.cap_waitrequest;
        const bool command = (t.win_read || t.win_write) && !t.win_waitrequest;
        if (t.response_valid) { answered_ = true; answer_ = t.response_error << 16 | t.response_data; }
        if (t.cap_writeresponsevalid) { require(cap_owed_ > 0, "an answer too many for the capture"); cap_owed_--; }
        stable();
        if (command) memory();
        // The sector buffer: data a clock after the address.
        const uint8_t a = t.buf_addr;
        if (t.buf_we && t.disk_req) {                              // the drive takes none for a request it forgot
            require(!t.disk_we, "a word for a write");
            buffer_[a * 2] = t.buf_wdata >> 8; buffer_[a * 2 + 1] = t.buf_wdata;
        }
        const uint16_t from_buffer = buffer_[a * 2] << 8 | buffer_[a * 2 + 1];
        const bool hard_done = t.disk_done, hard_error = t.disk_error;
        const int acks = t.drive_ack;
        const uint16_t drive_data = t.drive_rdata;

        t.clk = 1; t.eval(); clocks++;
        t.buf_rdata = from_buffer;
        if (cap_taken && !--cap_left_) { t.cap_write = 0; cap_owed_++; bursts++; }
        else if (cap_taken) capture_beat();
        capture();
        hard(hard_done, hard_error);
        for (int k = 0; k < 2; k++) drive(k, acks >> k & 1, drive_data);
        t.hard_fenced = t.frozen & 1 && !t.disk_req;              // as ata_drive has it
        serve();
        respond();
        t.eval();
        t.clk = 0; t.eval();
    }

private:
    bool answered_ = false;
    uint32_t answer_ = 0;

    // Avalon: a command that has to wait stays as it is.
    bool waited_ = false;
    std::array<uint32_t, 8> held_{};
    void stable() {
        const std::array<uint32_t, 8> now = {t.win_address, uint32_t(t.win_burstcount | t.win_read << 8 | t.win_write << 9),
                                             t.win_byteenable, t.win_writedata[0], t.win_writedata[1], t.win_writedata[2],
                                             t.win_writedata[3], 0};
        if (waited_) require(now == held_ || (now[1] >> 8 == 1 && now[0] == held_[0]), "a waiting command changes");
        held_ = now;
        waited_ = (t.win_read || t.win_write) && t.win_waitrequest;
    }

    // Memory. Writes land when they are answered at the latest; here at once.
    uint32_t at_ = 0;
    int beats_ = 0;
    std::deque<std::pair<uint64_t, std::array<uint32_t, 4>>> read_;
    std::deque<uint64_t> written_;
    void memory() {
        if (t.win_read) {
            require(!beats_ && t.win_burstcount == 1 && t.win_address >= BASE, "a strange read");
            std::array<uint32_t, 4> v;
            for (int i = 0; i < 4; i++) v[i] = word(t.win_address - BASE + 4 * i);
            read_.push_back({clocks + 5 + pick(40), v});
            return;
        }
        if (!beats_) { at_ = t.win_address; beats_ = t.win_burstcount; }
        require(at_ >= BASE && at_ - BASE < 0x10000000 && !(at_ & 15), "a write outside the window");
        for (int i = 0; i < 16; i++)
            if (t.win_byteenable >> i & 1) at(at_ - BASE + i) = t.win_writedata[i / 4] >> i % 4 * 8;
        at_ += 16;
        if (!--beats_) written_.push_back(clocks + 4 + pick(60));
    }
    void respond() {
        t.win_readdatavalid = !read_.empty() && read_.front().first <= clocks;
        if (t.win_readdatavalid) {
            for (int i = 0; i < 4; i++) t.win_readdata[i] = read_.front().second[i];
            read_.pop_front();
        } else for (int i = 0; i < 4; i++) t.win_readdata[i] = random();
        t.win_writeresponsevalid = !written_.empty() && written_.front() <= clocks;
        if (t.win_writeresponsevalid) written_.pop_front();
        t.win_waitrequest = chance(0.4);
    }

    // The capture writes bursts into the picture area, at most 12 without an answer.
    int cap_left_ = 0, cap_owed_ = 0;
    void capture_beat() { for (int i = 0; i < 4; i++) t.cap_writedata[i] = random(); }
    void capture() {
        if (t.cap_write || cap_owed_ >= 12 || !chance(capture_rate)) return;
        t.cap_write = 1; t.cap_burstcount = cap_left_ = 1 + pick(16); t.cap_byteenable = 0xffff;
        t.cap_address = BASE + 0xa00000 + pick(1000) * 4096;
        capture_beat();
    }

    // The machine's drive: whole sectors, compared with the host's image. A reset
    // takes the request away.
    Sector buffer_{}, sent_{};
    std::deque<std::pair<uint32_t, Sector>> asked_;              // the last writes: one that was cut off may arrive much later
    void hard(bool done, bool error) {
        if (done && t.disk_req) {
            const uint32_t lba = t.disk_lba;
            const bool bad = lba >= DISK_SECTORS;
            require(error == bad, "the wrong status for sector " + std::to_string(lba));
            if (bad) refused++;
            else if (t.disk_we) { require(image[lba] == sent_, "a sector arrives wrong"); writes++; }
            else { require(image[lba] == buffer_, "a sector reads wrong"); reads++; }
            t.disk_req = 0;
        } else if (t.disk_req && chance(reset_rate)) {
            t.disk_req = 0; dropped++;
            for (auto &b : buffer_) b = random();                  // the next command overwrites it
            return;
        }
        if (!t.disk_req && t.present & 1 && !t.held && !freeze_hard && chance(hard_rate)) {
            t.disk_req = 1; t.disk_we = pick(2);
            t.disk_lba = chance(0.03) ? DISK_SECTORS + pick(9) : pick(64) * 61;
            if (t.disk_we) { for (auto &b : buffer_) b = random(); sent_ = buffer_; asked_.push_back({t.disk_lba, sent_}); }
            if (asked_.size() > 1000) asked_.pop_front();
        }
    }

    // The runtime's server, De25PagedAtaServer::RunLoop: it copies a sector byte by
    // byte, slowly, and answers.
    bool serving_ = false;
    uint32_t last_number_ = 0;
    int copy_ = -1;
    void serve() {
        if (!serving_) return;
        const uint32_t number = word(PAGE), what = word(PAGE + 4);
        if (copy_ < 0) {
            if (!number) last_number_ = 0;
            else if (number != last_number_ && chance(0.05)) { last_number_ = number; what_ = what; copy_ = 0; }
            return;
        }
        require(number == last_number_ && what == what_, "a request changes while the host works on it");
        const uint32_t lba = what_ >> 4;
        require((what_ >> 1 & 7) == 0, "reserved bits are set");
        const bool bad = lba >= DISK_SECTORS;
        if (!bad && copy_ < 512) {
            for (int i = 0; i < 4; i++, copy_++)
                if (what_ & 1) incoming_[copy_] = at(SECTOR + copy_); else at(SECTOR + copy_) = image[lba][copy_];
            return;
        }
        if (!bad && what_ & 1) {
            require(std::find(asked_.begin(), asked_.end(), std::pair(lba, incoming_)) != asked_.end(),
                    "a request that was cut off tears a sector");
            image[lba] = incoming_;
        }
        for (int i = 0; i < 4; i++) at(PAGE + 8 + i) = last_number_ >> 8 * i;
        at(PAGE + 12) = bad ? 2 : 0;
        copy_ = -1;
    }
    uint32_t what_ = 0;
    Sector incoming_{};

    void drive(int k, bool ack, uint16_t data) {
        if (ack) {
            require(t.drive_req >> k & 1, "a floppy answer without a request");
            const uint32_t a = t.drive_addr[k] * 2;
            if (t.drive_we >> k & 1) { floppy[k][a] = t.drive_wdata[k] >> 8; floppy[k][a + 1] = t.drive_wdata[k]; }
            else require(!(t.present >> (1 + k) & 1) || data == (floppy[k][a] << 8 | floppy[k][a + 1]),
                         "a floppy word reads wrong");           // a disk may go out during a read
            words[k]++;
            t.drive_req &= ~(1 << k);
        } else if (!(t.drive_req >> k & 1) && t.present >> (1 + k) & 1 && chance(drive_rate[k])) {
            const bool write = pick(2) && !((t.frozen >> 1 | t.protect) >> k & 1);
            t.drive_req |= 1 << k;
            t.drive_we = (t.drive_we & ~(1 << k)) | write << k;
            t.drive_addr[k] = chance(0.5) ? pick(64) : pick(floppy[k].size() / 2);
            t.drive_wdata[k] = random();
        }
    }
};
}  // namespace

int main(int argc, char **argv) {
    int seed = 1;
    for (int i = 1; i + 1 < argc; i++) if (!strcmp(argv[i], "--seed")) seed = atoi(argv[i + 1]);
    Verilated::randSeed(seed);
    Bench b(seed);
    auto &t = b.t;

    // What the units say of themselves, and what they refuse.
    auto size = [&](int unit, int field) { return b.info(unit, field) | b.info(unit, field + 1) << 16; };
    require(size(0, 0) == MiB && size(0, 2) == 0x80000000 && b.info(0, 4) == 128, "wrong limits for the hard disk");
    for (int unit : {1, 2}) require(size(unit, 0) == ADF && size(unit, 2) == TRACKS && b.info(unit, 4) == 0, "wrong limits for a floppy");
    for (int unit : {0, 1, 2}) require(b.info(unit, STATE) == EMPTY && b.info(unit, FLAGS) == 0, "a unit should be empty");
    for (int f = 0; f < 8; f++) require(b.info(3, f) == 0, "unit 3 should read as nothing");
    b.refuses(BAD_INDEX, INFO, 64, 0); b.refuses(BAD_ARGUMENT, INFO, 5, 1);
    b.refuses(BAD_INDEX, CONTROL, 3, PREPARE); b.refuses(BAD_ARGUMENT, CONTROL, 0, 6);
    b.refuses(BAD_STATE, COMMIT_WORD, 0, DISK_SECTORS); b.refuses(BAD_INDEX, COMMIT_WORD, 24, 0);
    b.refuses(BAD_STATE, CONTROL, 1, FREEZE); b.refuses(BAD_STATE, CONTROL, 0, SAVED);
    b.refuses(BAD_STATE, DIRTY, 0, 0); b.refuses(BAD_INDEX, DIRTY, 128, 0);
    t.held = 0;
    b.refuses(BAD_STATE, CONTROL, 0, PREPARE);
    t.held = 1;
    b.ask(CONTROL, 0, PREPARE);
    require(b.info(0, STATE) == LOADING, "Prepare should leave the unit loading");
    b.refuses(BAD_INDEX, COMMIT_WORD, 1, 0);
    b.ask(COMMIT_WORD, 0, 2047); b.refuses(BAD_ARGUMENT, COMMIT_WORD, 1, 0); b.refuses(BAD_ARGUMENT, COMMIT_WORD, 1, 0x1000);
    b.ask(COMMIT_WORD, 1, 1);
    b.refuses(BAD_INDEX, COMMIT_WORD, 0, 0);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 2, 0); b.ask(COMMIT_WORD, 2, 100);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 3, 17); b.ask(COMMIT_WORD, 3, 16);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 4, 64);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 4, 43);                    // 100 * 16 * 43 is more than 67583
    b.ask(COMMIT_WORD, 4, 42); b.ask(COMMIT_WORD, 5, 0); b.ask(COMMIT_WORD, 6, 0);
    b.refuses(BAD_STATE, CONTROL, 0, COMMIT);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 7, 4);
    // Large disks: 19,914 cylinders of 16 * 63, one sector short and exactly, and
    // the most cylinders in the most sectors and one short of what they need.
    const auto shape = [&b](uint32_t sectors, uint32_t cylinders) {
        b.ask(CONTROL, 0, PREPARE);
        b.ask(COMMIT_WORD, 0, sectors & 0xffff); b.ask(COMMIT_WORD, 1, sectors >> 16);
        b.ask(COMMIT_WORD, 2, cylinders); b.ask(COMMIT_WORD, 3, 16);
    };
    shape(20073311, 19914); b.refuses(BAD_ARGUMENT, COMMIT_WORD, 4, 63);
    shape(20073312, 19914); b.ask(COMMIT_WORD, 4, 63);
    shape(66059279, 65535); b.refuses(BAD_ARGUMENT, COMMIT_WORD, 4, 63);
    shape(0x0fffffff, 65535); b.ask(COMMIT_WORD, 4, 63);
    require(b.info(0, 2) == 0 && b.info(0, 3) == 0x8000, "DiskInfo should still say 2 GiB");
    b.ask(CONTROL, 1, PREPARE);
    b.refuses(BAD_ARGUMENT, COMMIT_WORD, 8, 1440);
    // An ADF and raw tracks each have their own shape.
    for (bool raw : {false, true}) {
        const uint32_t shape[] = {raw ? TRACKS / 512 : ADF / 512, 0, raw ? 84u : 80u, 2, raw ? 32u : 11u};
        b.ask(CONTROL, 1, PREPARE);
        b.ask(COMMIT_WORD, 8, shape[0]); b.ask(COMMIT_WORD, 9, 0);
        b.refuses(BAD_ARGUMENT, COMMIT_WORD, 10, raw ? 80 : 84); b.ask(COMMIT_WORD, 10, shape[2]);
        b.refuses(BAD_ARGUMENT, COMMIT_WORD, 11, 1); b.ask(COMMIT_WORD, 11, 2);
        b.refuses(BAD_ARGUMENT, COMMIT_WORD, 12, raw ? 11 : 32); b.ask(COMMIT_WORD, 12, shape[4]);
    }

    // A hard disk goes in as soon as the grant is there.
    t.grant_valid = 1;
    b.capture_rate = 0.1;
    b.insert_hard_disk();
    printf("The operations answer as they should\n");

    // Everything at once, with floppies coming and going.
    t.held = 0;
    b.hard_rate = 0.05; b.reset_rate = 0.0001;
    b.run(400000);
    b.drive_rate[0] = b.drive_rate[1] = 0.02;
    require(b.insert_floppy(0, false, false) == READY, "DF0 is not ready");
    require(b.insert_floppy(1, false, true) == LOADING && b.info(2, FLAGS) == 8, "a damaged image is accepted");
    b.ask(CONTROL, 2, EJECT);
    require(b.info(2, STATE) == EMPTY && b.info(2, FLAGS) == 0, "Eject should leave nothing");
    require(b.insert_floppy(1, true, false) == READY && t.protect == 2, "DF1 is not ready, or not protected");
    require(b.info(1, EPOCH) != 0 && (b.info(1, FLAGS) & 1) && !(b.info(2, FLAGS) & 1), "the dirty flags are wrong");
    const auto original = b.floppy[1];
    b.run(300000);
    require(b.floppy[1] == original, "the protected disk was written");

    // Save DF0 while the machine works: no write between Freeze and Resume.
    b.drive_rate[0] = 0.2;
    b.run(20000);
    t.writing = 1;                                                  // a track is being written: Freeze waits for its end
    t.request = 1; t.opcode = CONTROL; t.index = 1; t.argument = FREEZE;
    b.run(5000);
    require(!(t.frozen & 2), "Freeze cuts a track");
    t.writing = 0;
    b.ask(CONTROL, 1, FREEZE);
    require((b.info(1, FLAGS) & 7) == 3, "DF0 should be frozen, dirty and quiet");
    std::vector<uint8_t> copy(ADF);
    for (uint32_t i = 0; i < ADF; i++) copy[i] = b.at(FLOPPIES + i);
    require(copy == b.floppy[0], "the image differs from what the drive wrote");
    const auto epoch = b.info(1, EPOCH);
    b.run(50000);
    require(b.info(1, EPOCH) == epoch, "a frozen disk is written");
    b.refuses(BAD_STATE, CONTROL, 1, EJECT);
    b.ask(CONTROL, 1, SAVED);
    require((b.info(1, FLAGS) & 3) == 2, "Saved should clear dirty and keep the disk frozen");
    b.ask(CONTROL, 1, RESUME);
    b.run(50000);
    require(b.info(1, EPOCH) != epoch, "Resume should let the drive write again");
    b.ask(CONTROL, 1, FREEZE); b.ask(CONTROL, 1, SAVED); b.ask(CONTROL, 1, EJECT);
    require(!(t.present & 2) && b.info(1, FLAGS) == 0, "DF0 should be empty");
    require(b.insert_floppy(0, false, false) == READY, "DF0 takes no second disk");
    b.run(200000);
    // Raw tracks, larger than an ADF, and an ADF after them.
    b.drive_rate[0] = 0.02;
    b.ask(CONTROL, 2, EJECT);
    require(b.insert_floppy(1, false, false, true) == READY, "DF1 takes no raw tracks");
    b.run(200000);
    b.ask(CONTROL, 1, FREEZE); b.ask(CONTROL, 1, SAVED); b.ask(CONTROL, 1, EJECT);
    require(b.insert_floppy(0, false, true, true) == LOADING, "damaged raw tracks are accepted");
    b.ask(CONTROL, 1, EJECT);
    require(b.insert_floppy(0, false, false) == READY, "DF0 takes no ADF beside raw tracks");
    b.run(100000);

    // Save the hard disk, then change it with a request cut off.
    b.freeze_hard = true;
    b.ask(CONTROL, 0, FREEZE);
    require((b.info(0, FLAGS) & 7) == 3, "the hard disk should be frozen, dirty and quiet");
    require(b.ask(DIRTY, 0) == 0, "the paged disk has no dirty map");
    b.ask(CONTROL, 0, SAVED); b.ask(CONTROL, 0, RESUME);
    require((b.info(0, FLAGS) & 3) == 0, "the hard disk should be clean");
    b.freeze_hard = false;
    b.reset_rate = 0.003;                                           // often now
    b.run(400000);
    b.reset_rate = 0;
    b.run(100000);
    t.held = 1; t.disk_req = 0;
    b.run(20000);
    b.insert_hard_disk();
    t.held = 0;
    b.run(300000);
    // Quiet: nothing may be left over.
    b.hard_rate = b.drive_rate[0] = b.drive_rate[1] = b.capture_rate = 0;
    b.run(100000);
    require(t.idle, "the window never comes to rest");
    printf("Disks: ok. %u sectors read, %u written, %u refused, %u requests cut off; %u and %u floppy words; %u captures; %.1fM clocks\n",
           b.reads, b.writes, b.refused, b.dropped, b.words[0], b.words[1], b.bursts, b.clocks / 1e6);
    require(b.reads > 100 && b.writes > 100 && b.refused > 5 && b.dropped > 100 && b.bursts > 1000, "too little work was done");
    t.final();
    return 0;
}
