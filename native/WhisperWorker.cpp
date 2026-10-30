// Private child process. No socket, temporary audio, Keychain or editor access.
// Input: big-endian sample count + language ID, then native little-endian Float32
// mono 16 kHz PCM. Output: big-endian byte count + UTF-8 JSON. arm64 only.
#include <whisper.h>
#include <ggml-backend.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <thread>
#include <chrono>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>
#include <iostream>

static bool read_all(void *dst, size_t count) {
    auto *p = static_cast<char *>(dst);
    while (count) { ssize_t n = read(STDIN_FILENO, p, count); if (n <= 0) return false; p += n; count -= n; }
    return true;
}
static std::string quoted(const std::string &s) {
    std::string result = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') { result += '\\'; result += c; }
        else if (c < 0x20) { const char *hex = "0123456789abcdef"; result += "\\u00"; result += hex[c >> 4]; result += hex[c & 15]; }
        else result += c;
    }
    return result + "\"";
}
static bool reply(const std::string &json) {
    uint32_t length = htonl(uint32_t(json.size()));
    std::cout.write(reinterpret_cast<char *>(&length), 4); std::cout << json; std::cout.flush();
    return bool(std::cout);
}
static int ms(std::chrono::steady_clock::time_point start) {
    return int(std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count());
}
int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const pid_t parent = pid_t(strtol(argv[1], nullptr, 10));
    if (parent <= 1 || getppid() != parent || std::string(whisper_version()) != "1.9.1") return 2;
    std::thread([parent] { while (getppid() == parent) std::this_thread::sleep_for(std::chrono::milliseconds(250)); _exit(0); }).detach();
    whisper_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
#ifndef ZIVOICE_STATIC_BACKENDS
    // Legacy developer builds use the existing Homebrew dynamic backends.
    // Portable builds link CPU/Metal backends and embed their Metal library.
    ggml_backend_load_all_from_path("/opt/homebrew/opt/ggml/libexec");
#endif
    const bool vad_only = std::string(argv[2]) == "--vad-only";
    auto cp = whisper_context_default_params(); cp.use_gpu = true; cp.flash_attn = true;
    auto *ctx = vad_only ? nullptr : whisper_init_from_file_with_params(argv[2], cp);
    if (!vad_only && !ctx) { reply("{\"status\":\"model_error\"}"); return 3; }
    auto vp = whisper_vad_default_context_params(); vp.n_threads = 4; vp.use_gpu = false;
    auto *vad = whisper_vad_init_from_file_with_params(argv[3], vp);
    if (!vad) { if (ctx) whisper_free(ctx); reply("{\"status\":\"vad_error\"}"); return 3; }
    if (!reply(std::string("{\"status\":\"ready\",\"version\":\"1.9.1\",\"mode\":\"") + (vad_only ? "vad-only" : "whisper") + "\"}")) return 4;
    // Precompute a finite numeric-token bias once. whisper.cpp's generic regex option
    // recompiles and scans the whole vocabulary on every decoding step.
    std::vector<int> numeric_tokens;
    for (int i = 0; ctx && i < whisper_n_vocab(ctx); i++) {
        const std::string token = whisper_token_to_str(ctx, i);
        if (token.find_first_of("0123456789") != std::string::npos) numeric_tokens.push_back(i);
    }
    uint32_t header[2];
    while (read_all(header, sizeof(header))) {
        const uint32_t count = ntohl(header[0]), language = ntohl(header[1]);
        // Bound untrusted framing before allocating; reject rather than truncate.
        if (!count || count > 16000 * 1800 || language > 3) break;
        std::vector<float> samples(count);
        if (!read_all(samples.data(), count * sizeof(float))) break;
        bool valid = true, nonzero = false;
        for (float x : samples) { if (!std::isfinite(x) || std::abs(x) > 1.01f) { valid = false; break; } nonzero |= x != 0; }
        if (!valid) { if (!reply("{\"status\":\"invalid_pcm\"}")) break; continue; }
        if (!nonzero) { if (!reply("{\"status\":\"no_speech\"}")) break; continue; }
        auto start = std::chrono::steady_clock::now();
        auto p = whisper_vad_default_params(); p.min_silence_duration_ms = 500; p.speech_pad_ms = 300;
        // Reset recurrent state for every utterance, retaining only model weights.
        auto *segments = whisper_vad_segments_from_samples(vad, p, samples.data(), int(count));
        if (!segments) { if (!reply("{\"status\":\"vad_error\"}")) break; continue; }
        const int speech = whisper_vad_segments_n_segments(segments);
        whisper_vad_free_segments(segments);
        int vad_ms = ms(start);
        if (!speech) { if (!reply("{\"status\":\"no_speech\",\"vadMs\":" + std::to_string(vad_ms) + "}")) break; continue; }
        if (vad_only) { if (!reply("{\"status\":\"speech\",\"vadMs\":" + std::to_string(vad_ms) + ",\"speechSegments\":" + std::to_string(speech) + "}")) break; continue; }
        // Gate with VAD, but decode the full original utterance. Do not splice out
        // 100ms intra-number pauses or quiet connecting syllables. No gain/route writes.
        auto params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
        params.n_threads = 4; params.beam_search.beam_size = 5;
        params.no_context = true; params.no_timestamps = true; params.token_timestamps = true;
        params.print_progress = false; params.print_realtime = false; params.print_timestamps = false;
        params.language = language == 1 ? "zh" : language == 2 ? "ja" : language == 3 ? "en" : "auto";
        // Domain hint only, with NO example amounts, digits, test phrases or history.
        params.initial_prompt = language == 1 ? "简体中文普通话口述。保留原文的否定、金额、数量、日期、时间和编号。" : nullptr;
        params.vad = false;
        // Prefer spoken Chinese numeral words, but do NOT prohibit Arabic
        // digits: a hard mask corrupted zero-prefixed IDs and mixed versions
        // in adversarial fixtures. No value, test answer or history is supplied.
        if (language == 1) {
            params.logits_filter_callback_user_data = &numeric_tokens;
            params.logits_filter_callback = [](whisper_context *, whisper_state *, const whisper_token_data *, int, float *logits, void *data) {
                for (int token : *static_cast<std::vector<int> *>(data)) logits[token] -= 3.0f;
            };
        }
        const int code = whisper_full(ctx, params, samples.data(), int(count));
        if (code) { if (!reply("{\"status\":\"decode_error\"}")) break; continue; }
        std::string text;
        for (int i = 0; i < whisper_full_n_segments(ctx); i++) text += whisper_full_get_segment_text(ctx, i);
        if (!reply("{\"status\":\"ok\",\"text\":" + quoted(text) + ",\"modelType\":" + quoted(whisper_model_type_readable(ctx)) + ",\"vadMs\":" + std::to_string(vad_ms) + ",\"inferenceMs\":" + std::to_string(ms(start)) + ",\"speechSegments\":" + std::to_string(speech) + "}")) break;
    }
    whisper_vad_free(vad); if (ctx) whisper_free(ctx);
    return 0;
}
