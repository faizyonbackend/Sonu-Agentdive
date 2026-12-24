import Foundation
import llama

public enum SonuLlamaError: LocalizedError, Sendable {
    case invalidFile(String)
    case modelLoadFailed(String)
    case contextCreationFailed
    case tokenizationFailed
    case promptTooLong(Int, Int)
    case decodeFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidFile(let msg): return msg
        case .modelLoadFailed(let path): return "Failed to load GGUF model at \(path)"
        case .contextCreationFailed: return "Failed to initialize llama context (low memory?)"
        case .tokenizationFailed: return "Failed to tokenize prompt"
        case .promptTooLong(let count, let maxCtx): return "Prompt too long (\(count) > \(maxCtx) tokens)"
        case .decodeFailed(let code): return "llama_decode failed with code \(code)"
        }
    }
}

private enum LlamaBackend {
    private static let initialized: Void = {
        let noop: @convention(c) (ggml_log_level, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { _, _, _ in }
        llama_log_set(noop, nil)
        llama_backend_init()
    }()

    static func ensure() {
        _ = initialized
    }
}

public actor SonuLlamaEngine {
    private let model: OpaquePointer
    private let vocab: OpaquePointer
    private let context: OpaquePointer
    private let nCtx: Int32
    private let nBatch: Int32
    private var cancelled = false

    public static func validateGGUF(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonuLlamaError.invalidFile("Model file not found.")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 10_000_000 else {
            throw SonuLlamaError.invalidFile("Model file is too small (\(size) bytes). Download was incomplete.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 4) ?? Data()
        guard String(data: magic, encoding: .ascii) == "GGUF" else {
            throw SonuLlamaError.invalidFile("Downloaded file is not a valid GGUF model.")
        }
    }

    public init(modelURL: URL, contextSize: Int32 = 1024, batchSize: Int32 = 512) throws {
        try Self.validateGGUF(at: modelURL)
        LlamaBackend.ensure()

        var modelParams = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelParams.n_gpu_layers = 0
        #endif

        guard let loadedModel = llama_model_load_from_file(modelURL.path, modelParams) else {
            throw SonuLlamaError.modelLoadFailed(modelURL.lastPathComponent)
        }

        let loadedVocab = llama_model_get_vocab(loadedModel)!
        let trainCtx = llama_model_n_ctx_train(loadedModel)
        let finalCtx = min(contextSize, max(512, trainCtx))
        let finalBatch = min(batchSize, finalCtx)

        var ctxParams = llama_context_default_params()
        let threads = Int32(min(4, max(1, ProcessInfo.processInfo.processorCount)))
        ctxParams.n_ctx = UInt32(finalCtx)
        ctxParams.n_batch = UInt32(finalBatch)
        ctxParams.n_threads = threads
        ctxParams.n_threads_batch = threads

        guard let ctx = llama_init_from_model(loadedModel, ctxParams) else {
            llama_model_free(loadedModel)
            throw SonuLlamaError.contextCreationFailed
        }

        self.model = loadedModel
        self.vocab = loadedVocab
        self.context = ctx
        self.nCtx = finalCtx
        self.nBatch = finalBatch
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    public func cancel() {
        cancelled = true
    }

    public func generate(
        systemPrompt: String,
        userPrompt: String,
        maxNewTokens: Int = 200,
        temperature: Float = 0.35
    ) throws -> String {
        cancelled = false

        // Always start from a clean KV cache so multi-turn calls never collide
        llama_memory_clear(llama_get_memory(context), true)

        let fullPrompt =
            "<|im_start|>system\n\(systemPrompt)<|im_end|>\n" +
            "<|im_start|>user\n\(userPrompt)<|im_end|>\n" +
            "<|im_start|>assistant\n"

        let tokens = try tokenize(fullPrompt, addBOS: true, parseSpecial: true)
        guard !tokens.isEmpty else {
            throw SonuLlamaError.tokenizationFailed
        }
        guard Int32(tokens.count) < nCtx - 16 else {
            throw SonuLlamaError.promptTooLong(tokens.count, Int(nCtx))
        }

        var batch = llama_batch_init(nBatch, 0, 1)
        defer { llama_batch_free(batch) }

        // Feed prompt tokens in chunks <= nBatch
        var offset = 0
        while offset < tokens.count {
            if cancelled { return "" }
            let chunkEnd = min(tokens.count, offset + Int(nBatch))
            batch.n_tokens = 0
            for i in offset..<chunkEnd {
                let idx = Int(batch.n_tokens)
                batch.token[idx] = tokens[i]
                batch.pos[idx] = Int32(i)
                batch.n_seq_id[idx] = 1
                if let seq = batch.seq_id[idx] { seq[0] = 0 }
                batch.logits[idx] = (i == tokens.count - 1) ? 1 : 0
                batch.n_tokens += 1
            }
            let rc = llama_decode(context, batch)
            guard rc == 0 else {
                throw SonuLlamaError.decodeFailed(rc)
            }
            offset = chunkEnd
        }

        let samplerParams = llama_sampler_chain_default_params()
        guard let sampler = llama_sampler_chain_init(samplerParams) else {
            throw SonuLlamaError.contextCreationFailed
        }
        defer { llama_sampler_free(sampler) }

        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(temperature))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))

        var curPos = Int32(tokens.count)
        let limit = min(Int(nCtx) - 1, Int(curPos) + maxNewTokens)
        var rawBytes: [UInt8] = []

        while Int(curPos) < limit && !cancelled {
            let nextToken = llama_sampler_sample(sampler, context, batch.n_tokens - 1)
            if llama_vocab_is_eog(vocab, nextToken) {
                break
            }

            rawBytes.append(contentsOf: tokenBytes(nextToken))

            // Check stop markers cleanly
            if let currentText = String(bytes: rawBytes, encoding: .utf8),
               currentText.contains("<|im_end|>") || currentText.contains("<|endoftext|>") {
                break
            }

            batch.n_tokens = 0
            batch.token[0] = nextToken
            batch.pos[0] = curPos
            batch.n_seq_id[0] = 1
            if let seq = batch.seq_id[0] { seq[0] = 0 }
            batch.logits[0] = 1
            batch.n_tokens = 1

            let rc = llama_decode(context, batch)
            guard rc == 0 else {
                throw SonuLlamaError.decodeFailed(rc)
            }
            curPos += 1
        }

        var output = String(decoding: rawBytes, as: UTF8.self)
        output = output.replacingOccurrences(of: "<|im_end|>", with: "")
        output = output.replacingOccurrences(of: "<|endoftext|>", with: "")
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tokenize(_ text: String, addBOS: Bool, parseSpecial: Bool) throws -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var capacity = max(64, utf8Count + 8)
        let buffer = UnsafeMutablePointer<llama_token>.allocate(capacity: Int(capacity))
        defer { buffer.deallocate() }

        let count = llama_tokenize(vocab, text, utf8Count, buffer, capacity, addBOS, parseSpecial)
        if count < 0 {
            let needed = -count + 4
            let bigger = UnsafeMutablePointer<llama_token>.allocate(capacity: Int(needed))
            defer { bigger.deallocate() }
            let count2 = llama_tokenize(vocab, text, utf8Count, bigger, needed, addBOS, parseSpecial)
            guard count2 >= 0 else { throw SonuLlamaError.tokenizationFailed }
            return (0..<Int(count2)).map { bigger[$0] }
        }
        return (0..<Int(count)).map { buffer[$0] }
    }

    private func tokenBytes(_ token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 32)
        var len = Int(llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false))
        if len < 0 {
            buf = [CChar](repeating: 0, count: -len)
            len = Int(llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false))
        }
        guard len > 0 else { return [] }
        return buf.prefix(len).map { UInt8(bitPattern: $0) }
    }
}
