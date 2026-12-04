// Emit bounded, complete Codex accounting events. Conversation lines are discarded.
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <cstdint>
#include <string>
#include <string_view>
#include <vector>
extern "C" {
struct ZSTD_DCtx_s;
using DCtx = ZSTD_DCtx_s;
struct In { const void *src; size_t size, pos; };
struct Out { void *dst; size_t size, pos; };
DCtx *ZSTD_createDStream();
size_t ZSTD_initDStream(DCtx *);
size_t ZSTD_decompressStream(DCtx *, Out *, In *);
size_t ZSTD_freeDStream(DCtx *);
unsigned ZSTD_isError(size_t);
}
struct Lines {
    std::string line;
    bool ignored = false, context = false;
    const bool quotas;
    uint64_t position, committed;
    Lines(uint64_t start, bool onlyQuotas): quotas(onlyQuotas), position(start), committed(start) {}
    void read(const char *p, size_t n) {
        while (n) {
            const auto *end = static_cast<const char *>(memchr(p, '\n', n));
            size_t len = end ? size_t(end - p) : n;
            if (!ignored) {
                if (line.empty() && len >= 160) context = std::string_view(p,160).find("\"turn_context\"") != std::string_view::npos;
                if (line.size() + len > 1024*1024) ignored = true;
                else {
                    line.append(p, len);
                    if (line.find("\"turn_context\"") < 160) context = true;
                    if (!(quotas && committed == 0) && !context && line.size() > 768 && line.find("\"token_count\"") == std::string::npos) ignored = true;
                }
            }
            const size_t consumed = len + (end != nullptr);
            position += consumed;
            if (end) {
                const bool header = quotas && committed == 0 && line.find("\"session_meta\"") < 160;
                committed = position;
                if (!quotas && ignored && context) puts("{\"type\":\"turn_context\",\"payload\":{}}");
                if (!ignored && (header || (!quotas && context) || (line.find("\"token_count\"") < 768 && line.find("\"event_msg\"") < 768))) {
                    fwrite(line.data(), 1, line.size(), stdout);
                    putchar('\n');
                }
                line.clear();
                ignored = false;
                context = false;
            }
            p += consumed;
            n -= consumed;
        }
    }
};
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    auto *file = fopen(argv[1], "rb");
    if (!file) return 3;
    uint64_t offset = strtoull(argv[2], nullptr, 10);
    const std::string mode(argv[3]);
    bool compressed = mode == "zst" || mode == "quota-zst";
    if (fseeko(file, offset, SEEK_SET)) return 3;
    Lines lines(offset, mode == "quota-zst" || mode == "quota-raw");
    std::vector<char> src(256*1024), dst(256*1024);
    DCtx *ctx = compressed ? ZSTD_createDStream() : nullptr;
    if (compressed && (!ctx || ZSTD_isError(ZSTD_initDStream(ctx)))) return 4;
    size_t remaining = 1;
    while (size_t len = fread(src.data(), 1, src.size(), file)) {
        if (!compressed) { lines.read(src.data(), len); continue; }
        In input{src.data(), len, 0};
        while (input.pos < input.size) {
            Out output{dst.data(), dst.size(), 0};
            remaining = ZSTD_decompressStream(ctx, &output, &input);
            if (ZSTD_isError(remaining)) return 4;
            lines.read(dst.data(), output.pos);
        }
    }
    if (ctx) ZSTD_freeDStream(ctx);
    bool ok = !ferror(file) && (!compressed || remaining == 0);
    fclose(file);
    if (!ok) return 5;
    printf("#%llu\n", static_cast<unsigned long long>(lines.committed));
    return ferror(stdout) ? 6 : 0;
}
