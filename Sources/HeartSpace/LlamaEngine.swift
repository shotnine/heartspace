import Foundation
import llama
import os

struct ChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable { case system, user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    /// Hidden messages are sent to the model but not shown (e.g. "begin the meditation").
    var hidden = false
}

enum LlamaError: LocalizedError {
    case loadFailed, contextFailed, tokenizeFailed, decodeFailed(Int32), templateFailed
    var errorDescription: String? {
        switch self {
        case .loadFailed: "Couldn't load the model file. Is it a valid .gguf?"
        case .contextFailed: "Couldn't create the model context (not enough memory?)."
        case .tokenizeFailed: "Couldn't tokenize the conversation."
        case .decodeFailed(let c): "The model stopped unexpectedly (code \(c))."
        case .templateFailed: "This model's chat format isn't supported."
        }
    }
}

/// Runs a GGUF model fully on-device with llama.cpp. One conversation at a time.
actor LlamaEngine {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var template: String?
    /// Tokens currently held in the KV cache, so each turn only processes what's new.
    private var cached: [llama_token] = []
    private(set) var loadedPath: String?
    /// Checked between tokens; settable while a reply is running (the actor is busy then).
    private let cancelFlag = OSAllocatedUnfairLock(initialState: false)
    /// While set, generation waits between tokens.
    private let pauseFlag = OSAllocatedUnfairLock(initialState: false)

    static let contextSize: UInt32 = 4096

    init() { llama_backend_init() }

    func load(path: String) throws {
        if loadedPath == path, ctx != nil { return }
        unload()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 99
        guard let m = llama_model_load_from_file(path, mp) else { throw LlamaError.loadFailed }
        var cp = llama_context_default_params()
        cp.n_ctx = Self.contextSize
        cp.n_batch = 512
        let threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else {
            llama_model_free(m)
            throw LlamaError.contextFailed
        }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        if let t = llama_model_chat_template(m, nil) { template = String(cString: t) }
        loadedPath = path
        cached = []
    }

    func unload() {
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
        ctx = nil; model = nil; vocab = nil; template = nil; loadedPath = nil; cached = []
    }

    nonisolated func cancel() { cancelFlag.withLock { $0 = true } }
    nonisolated func setPaused(_ p: Bool) { pauseFlag.withLock { $0 = p } }

    private func waitWhilePaused() {
        while pauseFlag.withLock({ $0 }), !cancelFlag.withLock({ $0 }) { usleep(50_000) }
    }

    /// Streams the assistant's reply piece by piece.
    func reply(to messages: [ChatMessage], temperature: Float, onPiece: @Sendable (String) -> Void) throws {
        guard let ctx, let vocab else { throw LlamaError.contextFailed }
        cancelFlag.withLock { $0 = false }

        // Fit the conversation: keep the system prompt, drop the oldest turns until it fits.
        var convo = messages
        var tokens = try tokenize(prompt: try format(convo))
        let budget = Int(Self.contextSize) - 700
        while tokens.count > budget, let drop = convo.firstIndex(where: { $0.role != .system }), convo.count > 2 {
            convo.remove(at: drop)
            tokens = try tokenize(prompt: try format(convo))
        }

        // Reuse the matching prefix already in the KV cache.
        var common = 0
        while common < min(cached.count, tokens.count) - 1, cached[common] == tokens[common] { common += 1 }
        let mem = llama_get_memory(ctx)
        if !llama_memory_seq_rm(mem, 0, llama_pos(common), -1) {
            llama_memory_clear(mem, true)
            common = 0
        }
        cached = Array(tokens[..<common])

        var pending = Array(tokens[common...])
        while !pending.isEmpty {
            let chunk = Array(pending.prefix(512))
            pending.removeFirst(chunk.count)
            try decode(chunk)
        }

        let sparams = llama_sampler_chain_default_params()
        guard let sampler = llama_sampler_chain_init(sparams) else { throw LlamaError.contextFailed }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 128, 1.1, 0, 0))
        llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.05, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.95, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))

        var bytes: [CChar] = []
        let maxNew = 600
        for _ in 0..<maxNew {
            waitWhilePaused()
            if cancelFlag.withLock({ $0 }) { break }
            let tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            bytes += piece(tok)
            // Only emit once the bytes form valid UTF-8 (multi-byte characters can span tokens).
            if let s = String(validatingUTF8: bytes + [0]) {
                onPiece(s)
                bytes.removeAll()
            }
            try decode([tok])
        }
    }

    private func decode(_ toks: [llama_token]) throws {
        guard let ctx else { throw LlamaError.contextFailed }
        var toks = toks
        let rc = toks.withUnsafeMutableBufferPointer { buf in
            llama_decode(ctx, llama_batch_get_one(buf.baseAddress, Int32(buf.count)))
        }
        guard rc == 0 else { throw LlamaError.decodeFailed(rc) }
        cached += toks
    }

    private func piece(_ tok: llama_token, special: Bool = false) -> [CChar] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, tok, &buf, Int32(buf.count), 0, special)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, tok, &buf, Int32(buf.count), 0, special)
        }
        return Array(buf.prefix(Int(max(0, n))))
    }

    private func format(_ messages: [ChatMessage]) throws -> String {
        // Keep C strings alive while llama reads them.
        let roles = messages.map { strdup($0.role.rawValue) }
        let texts = messages.map { strdup($0.text) }
        defer { (roles + texts).forEach { free($0) } }
        var chat = zip(roles, texts).map { llama_chat_message(role: $0, content: $1) }
        var buf = [CChar](repeating: 0, count: 16_384)
        var n = llama_chat_apply_template(template, &chat, chat.count, true, &buf, Int32(buf.count))
        if n > buf.count {
            buf = [CChar](repeating: 0, count: Int(n) + 1)
            n = llama_chat_apply_template(template, &chat, chat.count, true, &buf, Int32(buf.count))
        }
        guard n > 0 else { throw LlamaError.templateFailed }
        return String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private func tokenize(prompt: String) throws -> [llama_token] {
        let utf8 = Array(prompt.utf8CString)
        // Most chat templates already write the BOS token; don't add a second one.
        let bos = String(decoding: piece(llama_vocab_bos(vocab), special: true).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let addBOS = bos.isEmpty || !prompt.hasPrefix(bos)
        var out = [llama_token](repeating: 0, count: utf8.count + 16)
        var n = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &out, Int32(out.count), addBOS, true)
        if n < 0 {
            out = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, utf8, Int32(utf8.count - 1), &out, Int32(out.count), addBOS, true)
        }
        guard n >= 0 else { throw LlamaError.tokenizeFailed }
        return Array(out.prefix(Int(n)))
    }
}
