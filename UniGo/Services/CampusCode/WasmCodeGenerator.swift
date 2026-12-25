import Foundation
import WebKit

/// 本地 WASM 出码：WKWebView 加载使用者自备导入的算法文件，
/// JS 侧是按 wasm-bindgen 标准 ABI 自写的最小调用层
/// （字符串经 malloc/realloc 传入、结果经栈上回传区读出）。
/// 算法文件不随应用分发、不进代码仓；密钥只经 JS 桥在内存传递，
/// 不写日志、不落盘。宿主导入函数一律吞掉输出，防密钥泄漏到控制台。
@MainActor
final class WasmCodeGenerator {
    private var webView: WKWebView?
    private var initialized = false

    /// 准备 WebView 并实例化算法文件。文件缺失或损坏时抛错，
    /// 调用方引导重新导入，不白屏。
    func prepare() async throws {
        if initialized, webView != nil { return }
        let data = try Data(contentsOf: CampusCodeService.wasmFileURL)
        guard data.count > 8,
              data.prefix(4) == Data([0x00, 0x61, 0x73, 0x6D])
        else {
            throw ServiceError.transport("算法文件无效，请重新导入")
        }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.isHidden = true
        webView = view
        initialized = false
        _ = try await view.callAsyncJavaScript(
            Self.bootstrapScript,
            arguments: ["wasmBase64": data.base64EncodedString()],
            in: nil, contentWorld: .page)
        initialized = true
    }

    /// create_context(key, stuempno) 初始化上下文，返回是否成功。
    func createContext(key: String, stuempno: String) async throws -> Bool {
        guard let webView, initialized else {
            throw ServiceError.transport("算法文件尚未就绪")
        }
        let result = try await webView.callAsyncJavaScript(
            "return window.__unigoCreateContext(key, stuempno);",
            arguments: ["key": key, "stuempno": stuempno],
            in: nil, contentWorld: .page)
        return (result as? Bool) ?? false
    }

    /// generate_uniqrcode(encrypted, privateKey, 秒级时间戳) 本地出码。
    func generate(
        encrypted: String, privateKey: String, timestamp: TimeInterval
    ) async throws -> String {
        guard let webView, initialized else {
            throw ServiceError.transport("算法文件尚未就绪")
        }
        let result = try await webView.callAsyncJavaScript(
            "return window.__unigoGenerate(encrypted, privateKey, ts);",
            arguments: [
                "encrypted": encrypted,
                "privateKey": privateKey,
                "ts": timestamp,
            ],
            in: nil, contentWorld: .page)
        guard let code = result as? String, !code.isEmpty else {
            throw ServiceError.transport("出码失败，请重新导入令牌刷新密钥")
        }
        return code
    }

    func reset() {
        webView = nil
        initialized = false
    }

    /// 自写最小调用层：只实现本算法文件实际导入的 9 个宿主函数。
    /// alert/log/error 输出全部吞掉，避免密钥材料进控制台。
    private static let bootstrapScript = """
    const bytes = Uint8Array.from(atob(wasmBase64), c => c.charCodeAt(0));
    const heap = new Array(128).fill(undefined);
    heap.push(undefined, null, true, false);
    let heapNext = heap.length;
    function heapPush(obj) {
      if (heapNext === heap.length) heap.push(heap.length + 1);
      const idx = heapNext;
      heapNext = heap[idx];
      heap[idx] = obj;
      return idx;
    }
    function heapGet(idx) { return heap[idx]; }
    function heapDrop(idx) {
      if (idx < 132) return;
      heap[idx] = heapNext;
      heapNext = idx;
    }
    function heapTake(idx) {
      const obj = heapGet(idx);
      heapDrop(idx);
      return obj;
    }
    let exportsRef = null;
    const decoder = new TextDecoder('utf-8', { ignoreBOM: true, fatal: true });
    const encoder = new TextEncoder('utf-8');
    function memoryBytes() { return new Uint8Array(exportsRef.memory.buffer); }
    function readString(ptr, len) {
      return decoder.decode(memoryBytes().subarray(ptr, ptr + len));
    }
    let lastWritten = 0;
    function passString(str) {
      const buf = encoder.encode(str);
      const ptr = exportsRef.__wbindgen_malloc(buf.length);
      memoryBytes().subarray(ptr, ptr + buf.length).set(buf);
      lastWritten = buf.length;
      return ptr;
    }
    const imports = { wbg: {
      __wbg_alert_dd83a0ac13bdda71: function(ptr, len) {},
      __wbg_now_b4429909eae1effe: function() { return Date.now(); },
      __wbg_log_86ffe852ec4efe0e: function(ptr, len) {},
      __wbindgen_error_new: function(ptr, len) {
        return heapPush(new Error(readString(ptr, len)));
      },
      __wbg_new_693216e109162396: function() { return heapPush(new Error()); },
      __wbg_stack_0ddaca5d1abfb52f: function(retptr, idx) {
        const stack = heapGet(idx).stack || '';
        const ptr = passString(stack);
        const view = new Int32Array(exportsRef.memory.buffer);
        view[retptr / 4 + 1] = lastWritten;
        view[retptr / 4 + 0] = ptr;
      },
      __wbg_error_09919627ac0992f5: function(ptr, len) {
        exportsRef.__wbindgen_free(ptr, len);
      },
      __wbindgen_object_drop_ref: function(idx) { heapTake(idx); },
      __wbindgen_throw: function(ptr, len) {
        throw new Error(readString(ptr, len));
      },
    }};
    const instance = await WebAssembly.instantiate(bytes, imports);
    exportsRef = instance.instance.exports;
    window.__unigoCreateContext = function(key, stuempno) {
      const keyPtr = passString(key);
      const keyLen = lastWritten;
      const noPtr = passString(stuempno);
      const noLen = lastWritten;
      return exportsRef.create_context(keyPtr, keyLen, noPtr, noLen) !== 0;
    };
    window.__unigoGenerate = function(encrypted, privateKey, ts) {
      const retptr = exportsRef.__wbindgen_add_to_stack_pointer(-16);
      let resultPtr = 0;
      let resultLen = 0;
      try {
        const encPtr = passString(encrypted);
        const encLen = lastWritten;
        const pkPtr = passString(privateKey);
        const pkLen = lastWritten;
        exportsRef.generate_uniqrcode(retptr, encPtr, encLen, pkPtr, pkLen, ts);
        const view = new Int32Array(exportsRef.memory.buffer);
        resultPtr = view[retptr / 4 + 0];
        resultLen = view[retptr / 4 + 1];
        const errIdx = view[retptr / 4 + 2];
        const hasErr = view[retptr / 4 + 3];
        if (hasErr) {
          resultPtr = 0;
          resultLen = 0;
          throw heapTake(errIdx);
        }
        return readString(resultPtr, resultLen);
      } finally {
        exportsRef.__wbindgen_add_to_stack_pointer(16);
        if (resultPtr !== 0) exportsRef.__wbindgen_free(resultPtr, resultLen);
      }
    };
    return true;
    """
}
