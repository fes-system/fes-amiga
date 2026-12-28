// SPDX-License-Identifier: GPL-3.0-or-later
// Boots the CD32's two ROMs, and a disc, with the FES 68EC020.
//   Va1200_sim_top --rom FILE --ext FILE [--disc FILE.iso|FILE.cue] [--ntsc] [--frames N] [--every N] [--picture FILE.ppm]
//                  [--wav FILE] [--save FILE] [--press BUTTON@FRAME[+FRAMES]]... [--log] [--trace N] [--expect CRC] [--seed N]
// A CUE sheet may name an ISO, BINs and WAVs. --save keeps the save memory. --press is one of up, down, left, right,
// red, blue, green, yellow, rwd, ffw, play, mouse (its left button), mouse-right and mouse-down. --log prints what goes
// between Akiko and the drive.
#include "Va1200_sim_top.h"
#include "Va1200_sim_top___024root.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

static const int WIDTH = 1824, HEIGHT = 320;                  // 35 ns pixels, lines

static uint32_t crop(const std::vector<uint32_t>& frame, const std::string& path) {
    const int LEFT = 392, TOP = 26, W = 1432, H = 286;
    FILE* f = path.empty() ? nullptr : fopen(path.c_str(), "wb");
    if (f) fprintf(f, "P6\n%d %d\n255\n", W / 2, 2 * H);
    uint32_t crc = ~0u;
    for (int y = 0; y < 2 * H; y++)
        for (int x = 0; x < W; x += 2) {
            uint32_t c = frame[(TOP + y / 2) * WIDTH + (LEFT + x) % WIDTH];
            if (f) { fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
            crc ^= c;
            for (int i = 0; i < 24; i++) crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
        }
    if (f) fclose(f);
    return ~crc;
}
static std::vector<uint8_t> load(const std::string& path) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) { printf("cannot open %s\n", path.c_str()); exit(2); }
    fseek(f, 0, SEEK_END); std::vector<uint8_t> v(ftell(f)); rewind(f);
    v.resize(fread(v.data(), 1, v.size(), f)); fclose(f);
    return v;
}

// A disc: tracks one after the other from 00:02:00, the pregaps of a CUE sheet left out.
struct Track { int number, start, sectors; bool audio; int size; std::vector<uint8_t> data; };
struct Disc {
    std::vector<Track> tracks;
    int end = 150;
    void add(int number, bool audio, int size, std::vector<uint8_t> data) {
        int n = (data.size() + size - 1) / size; data.resize(size_t(n) * size);
        tracks.push_back({number, end, n, audio, size, std::move(data)}); end += n;
    }
    void open(const std::string& path) {
        if (path.size() < 4 || path.substr(path.size() - 4) != ".cue") { add(1, false, 2048, load(path)); return; }
        const size_t slash = path.rfind('/');
        const std::string dir = slash == std::string::npos ? "" : path.substr(0, slash + 1);
        auto text = load(path); text.push_back('\n');
        // A track is what its file has from its INDEX 01 to the first index of the next one there.
        struct Entry { int number, size; bool audio; std::string file; int first, from; };
        std::vector<Entry> sheet;
        std::string line, file;
        for (char c : text) {
            if (c != '\n') { if (c != '\r') line += c; continue; }
            char type[32]; int number, m, sec, f;
            const size_t q = line.find('"');
            if (line.find("FILE") != std::string::npos && q != std::string::npos) file = dir + line.substr(q + 1, line.rfind('"') - q - 1);
            else if (sscanf(line.c_str(), " TRACK %d %31s", &number, type) == 2)
                sheet.push_back({number, !strcmp(type, "MODE1/2048") ? 2048 : 2352, !strcmp(type, "AUDIO"), file, -1, 0});
            else if (sscanf(line.c_str(), " INDEX %d %d:%d:%d", &number, &m, &sec, &f) == 4 && number < 2 && !sheet.empty()) {
                auto& e = sheet.back();
                e.from = (m * 60 + sec) * 75 + f;
                if (e.first < 0) e.first = e.from;
            }
            line.clear();
        }
        for (size_t i = 0; i < sheet.size(); i++) {
            auto& e = sheet[i];
            auto data = load(e.file);
            if (data.size() > 44 && !memcmp(data.data(), "RIFF", 4)) data.erase(data.begin(), data.begin() + 44);
            size_t to = data.size();
            if (i + 1 < sheet.size() && sheet[i + 1].file == e.file) to = std::min(to, size_t(sheet[i + 1].first) * e.size);
            const size_t from = std::min(to, size_t(e.from) * e.size);
            add(e.number, e.audio, e.size, {data.begin() + from, data.begin() + to});
        }
    }
    const Track* at(int frame) const {
        for (auto& t : tracks) if (frame >= t.start && frame < t.start + t.sectors) return &t;
        return nullptr;
    }
    static uint8_t bcd(int v) { return v / 10 << 4 | v % 10; }
    void sector(int frame, uint8_t* out) const {
        memset(out, 0, 2352);
        const Track* t = at(frame); if (!t) return;
        const uint8_t* from = &t->data[size_t(frame - t->start) * t->size];
        if (t->size == 2352) { memcpy(out, from, 2352); return; }
        memset(out + 1, 255, 10);
        out[12] = bcd(frame / 4500); out[13] = bcd(frame / 75 % 60); out[14] = bcd(frame % 75); out[15] = 1;
        memcpy(out + 16, from, 2048);
    }
};

int main(int argc, char** argv) {
    std::string rom, ext, disc_path, picture, wav, save; int frames = 50, every = 0, seed = 1; size_t trace = 0;
    bool ntsc = false, check = false, talk = false; uint32_t expect = 0;
    struct Press { int button, from, to; }; std::vector<Press> presses;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&] { if (++i == argc) { printf("%s needs a value\n", a.c_str()); exit(2); } return argv[i]; };
        if (a == "--rom") rom = next();
        else if (a == "--ext") ext = next();
        else if (a == "--disc") disc_path = next();
        else if (a == "--picture") picture = next();
        else if (a == "--wav") wav = next();
        else if (a == "--save") save = next();
        else if (a == "--frames") frames = atoi(next());
        else if (a == "--every") every = atoi(next());
        else if (a == "--seed") seed = atoi(next());
        else if (a == "--trace") trace = atoi(next());
        else if (a == "--log") talk = true;
        else if (a == "--expect") { expect = strtoul(next(), nullptr, 16); check = true; }
        else if (a == "--ntsc") ntsc = true;
        else if (a == "--press") {
            static const char* NAMES[] = {"blue", "red", "yellow", "green", "ffw", "rwd", "play", "up", "down", "left", "right", "mouse", "mouse-right", "mouse-down"};
            std::string p = next(); const size_t at = p.find('@'), plus = p.find('+');
            int b = 0; while (b < 14 && p.substr(0, at) != NAMES[b]) b++;
            if (b == 14 || at == std::string::npos) { printf("%s is no button\n", p.c_str()); return 2; }
            const int from = atoi(p.c_str() + at + 1);
            presses.push_back({b, from, from + (plus == std::string::npos ? 5 : atoi(p.c_str() + plus + 1))});
        } else { printf("unknown option %s\n", a.c_str()); return 2; }
    }
    if (rom.empty() || ext.empty()) { puts("--rom or --ext is missing"); return 2; }
    VerilatedContext ctx; ctx.randReset(2); ctx.randSeed(seed);
    Va1200_sim_top t{&ctx};
    auto image = load(rom), upper = load(ext);
    if (image.size() != 1 << 19 || upper.size() != 1 << 19) { puts("the ROMs are not 512 KB each"); return 2; }
    image.insert(image.end(), upper.begin(), upper.end());
    Disc disc; if (!disc_path.empty()) disc.open(disc_path);
    auto& r = *t.rootp;
    for (size_t i = 0; i < 1 << 18; i++)
        r.a1200_sim_top__DOT__rom[i] = image[4 * i] << 24 | image[4 * i + 1] << 16 | image[4 * i + 2] << 8 | image[4 * i + 3];
    for (size_t i = 0; i < 1 << 18; i++) r.a1200_sim_top__DOT__ram[i] = 0;
    std::vector<uint8_t> kept(1024, 0);
    if (FILE* f = save.empty() ? nullptr : fopen(save.c_str(), "rb")) { if (fread(kept.data(), 1, 1024, f) != 1024) puts("a short save file"); fclose(f); }
    t.ntsc = ntsc; t.fast_ram = t.fd_disk_in = t.fd_protect = t.fd_raw = t.fd_ack = t.hd_present = t.hd_done = t.hd_buf_we = t.key_valid = t.key_up = 0;
    t.fd_rdata = 0; t.hd_sectors = 0; t.hd_buf_addr = 0; t.hd_buf_wdata = 0; t.key_code = 0;
    t.joy0_n = t.joy1_n = 15; t.fire0_n = t.fire1_n = 3; t.pad_fitted = 2; t.pad0 = t.pad1 = 0;
    t.cd_disc = !disc.tracks.empty(); t.cd_first = 1; t.cd_last = disc.tracks.empty() ? 1 : disc.tracks.back().number;
    t.cd_word_valid = t.cd_read_error = 0; t.cd_word = 0; t.cd_toc_data = 0; t.nv_we = 0; t.nv_addr = 0; t.nv_wdata = 0; t.rst = 1; t.clk = 0;

    std::vector<uint32_t> frame(WIDTH * HEIGHT), last;
    std::vector<int16_t> sound; const double RATE = ntsc ? 28636360. : 28375160.; double sample = 0;
    int n = 0, last_y = 0; bool as = true; uint64_t clocks = 0; int moving = 0, mouse_x = 0, mouse_y = 0;
    std::deque<std::string> log;
    uint8_t sector[2352]; int at = 0, word = -1; long wait = 0, sectors = 0;
    while (n < frames) {
        if (clocks == 4096) t.rst = 0;
        // The save memory's contents go in during the reset.
        if (clocks < 4096) { t.nv_we = !(clocks & 1) && clocks < 2048; t.nv_addr = clocks >> 1 & 1023; t.nv_wdata = kept[clocks >> 1 & 1023]; } else t.nv_we = 0;
        t.clk = 0; t.eval();
        int y = t.video_y;
        if (y < last_y) {
            last = frame; n++;
            if (every && n % every == 0) {
                printf("frame %d: %ld sectors, the processor is at %06x\n", n, sectors, t.o_addr); fflush(stdout);
                if (!picture.empty()) { size_t dot = picture.rfind('.'); crop(last, picture.substr(0, dot) + "_" + std::to_string(n) + picture.substr(dot)); }
            }
            int held = 0; for (auto& p : presses) if (n >= p.from && n < p.to) held |= 1 << p.button;
            t.pad1 = held & 127; t.joy1_n = ~(held >> 7) & 15; t.fire0_n = 3 & ~(held >> 11 & 1); moving = held >> 12;
        }
        last_y = y;
        if (moving && clocks % 57344 == 0) {                  // ten steps in a frame
            mouse_x += moving & 1; mouse_y += moving >> 1;
            t.joy0_n = ~((mouse_x & 2) << 2 | (mouse_y & 2) << 1 | ((mouse_x ^ mouse_x >> 1) & 1) << 1 | ((mouse_y ^ mouse_y >> 1) & 1)) & 15;
        }
        frame[(y % HEIGHT) * WIDTH + (t.video_x * 2 + !(t.phase & 1)) % WIDTH] = t.rgb;
        if (trace && as && !t.o_as_n) {
            char b[80]; snprintf(b, sizeof b, "%llu %s %06x", (unsigned long long)clocks, t.o_rw ? "read" : "write", t.o_addr);
            log.push_back(b); if (log.size() > trace) log.pop_front();
        }
        if (trace && !as && t.o_as_n) { char b[20]; snprintf(b, sizeof b, " %08x", t.o_rw ? t.o_din : t.o_dout); if (!log.empty()) log.back() += b; }
        as = t.o_as_n;
        if (t.o_halted && clocks > 5000) { puts("the processor has halted"); break; }
        if (!wav.empty() && (sample += 44100 / RATE) >= 1) { sample -= 1; sound.push_back(t.audio_l); sound.push_back(t.audio_r); }

        const int track = t.cd_toc_track; const bool take = t.cd_word_take && t.cd_word_valid, start = t.cd_read_start, stop = t.cd_read_stop; const uint32_t from = t.cd_read_from;
        const bool to_drive = talk && r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__run, news = talk && r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__rx_valid && r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__rx_ready;
        if (to_drive) {
            printf("%8.3f ms frame %d: command", clocks * 1000 / RATE, n);
            for (int i = 0; i < ((r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__cmd[0] & 15) == 4 ? 12 : 2); i++) printf(" %02x", r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__cmd[i]);
            puts("");
        }
        if (news) {
            static std::string s; char b[8]; snprintf(b, sizeof b, " %02x", r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__rx_data); s += b;
            if (r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__out_at == r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__drive_i__DOT__out_len) { printf("%8.3f ms frame %d: answer %s\n", clocks * 1000 / RATE, n, s.c_str()); s.clear(); }
        }
        t.clk = 1; t.eval();
        // The disc: the table a clock later, sectors after a pause.
        { int b = disc.end, control = disc.tracks.empty() || !disc.tracks.back().audio ? 4 : 0;
          for (auto& k : disc.tracks) if (k.number == track) { b = k.start; control = k.audio ? 0 : 4; }
          t.cd_toc_data = control << 20 | b / 4500 << 13 | b / 75 % 60 << 7 | b % 75; }
        if (start) { at = (from >> 13) * 4500 + (from >> 7 & 63) * 75 + (from & 127); word = 0; wait = 30000; t.cd_word_valid = 0; if (talk) printf("%8.3f ms frame %d: read from %d\n", clocks * 1000 / RATE, n, at); }
        else if (stop) { word = -1; t.cd_word_valid = 0; }
        else if (take) { t.cd_word_valid = 0; if (++word == 588) { word = 0; at++; sectors++; } }
        else if (wait) wait--;
        else if (word >= 0 && !t.cd_word_valid && at < disc.end) {
            if (word == 0) disc.sector(at, sector);
            t.cd_word = sector[4 * word] << 24 | sector[4 * word + 1] << 16 | sector[4 * word + 2] << 8 | sector[4 * word + 3]; t.cd_word_valid = 1;
        }
        clocks++;
    }
    for (auto& s : log) puts(s.c_str());
    if (!save.empty()) {
        for (int i = 0; i < 1024; i++) kept[i] = r.a1200_sim_top__DOT__machine__DOT__cd32__DOT__save_i__DOT__mem[i];
        if (FILE* f = fopen(save.c_str(), "wb")) { fwrite(kept.data(), 1, 1024, f); fclose(f); }
    }
    if (!wav.empty()) {
        FILE* f = fopen(wav.c_str(), "wb"); const uint32_t bytes = sound.size() * 2;
        const uint32_t head[11] = {0x46464952, bytes + 36, 0x45564157, 0x20746d66, 16, 0x20001, 44100, 176400, 0x100004, 0x61746164, bytes};
        if (f) { fwrite(head, 4, 11, f); fwrite(sound.data(), 2, sound.size(), f); fclose(f); }
    }
    uint32_t crc = last.empty() ? 0 : crop(last, picture);
    printf("%s %d frames, %ld sectors, picture %08x\n", ntsc ? "NTSC" : "PAL", n, sectors, crc);
    if (check && crc != expect) { printf("the picture should be %08x\n", expect); return 1; }
    return n < frames;
}
