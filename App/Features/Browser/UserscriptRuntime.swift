import Foundation
@preconcurrency import WebKit

/// 油猴运行时：把匹配的脚本注入 WKWebView，并处理脚本发回的 GM_* 调用。
///
/// 注入策略：
/// - 每个脚本包成独立 IIFE，GM_* 函数定义在闭包里 —— 页面看不到，也不会被其它脚本污染；
/// - 注入到 **page world**（`WKContentWorld.page`），这样 `unsafeWindow` 能摸到页面自身变量；
/// - `GM_getValue` 是同步 API，靠「注入前把该脚本的存储值内联成 JSON 字面量」实现同步读取，
///   写入仍走 messageHandler 异步落盘（同页面内读自己刚写的值也是准的）。
@MainActor
final class LNUserscriptRuntime: NSObject, WKScriptMessageHandler {
    nonisolated static let messageHandlerName = "ln_userscript"

    private let store: LNUserscriptStore
    private weak var webView: WKWebView?
    /// Scripts injected into the current main-frame document. A bridge
    /// message is only honoured for one of these (or for a frame whose URL
    /// the claimed script matches), so arbitrary pages / cross-origin
    /// iframes cannot drive GM_* — in particular GM_xmlhttpRequest —
    /// just by knowing the handler name.
    private var installedScriptIDs: Set<UUID> = []

    /// Bumped on every main-frame navigation (see `installScripts`).
    /// A GM_xmlhttpRequest captures the generation it was issued in and
    /// its response is only delivered if that generation is still
    /// current, so a slow response can never land in the document the
    /// user has since navigated to (where `window.__lnXHR` would be a
    /// different page's function, possibly a different origin's).
    private var navigationGeneration = 0

    /// Per-script bridge secret, generated once per runtime session and
    /// embedded only inside that script's injected closure. Every
    /// bridge message must carry it (the injected `__lnPost` adds it),
    /// so page JS — or another userscript — that merely learns a
    /// script's UUID cannot forge GM_* calls (setValue/deleteValue/xhr)
    /// in its name. Kept stable across navigations within the session
    /// so a back/forward-cache restore, whose document still holds the
    /// old closure, keeps working; it is never exposed to the page.
    private var bridgeTokens: [UUID: String] = [:]

    /// Name of the page-global XHR response dispatcher. Randomized per
    /// runtime session so page JS cannot pre-plant or guess it (the
    /// fixed `__lnXHR` name could be planted before a document-end
    /// script ran, or overwritten afterwards to intercept responses).
    private let xhrCallbackName = "__lnXHR_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

    /// Upper bound for a GM_xmlhttpRequest response body.
    private static let maxXHRResponseBytes = 32 * 1024 * 1024

    init(store: LNUserscriptStore) {
        self.store = store
        super.init()
    }

    func attach(to webView: WKWebView) {
        self.webView = webView
    }

    // MARK: 注入

    /// 导航开始前调用：清掉上一次的脚本，按本次 URL 重新装配。
    /// 必须在 `decidePolicyFor` 里（放行之前）调用，WKWebView 会在随后的加载中读取。
    func installScripts(for url: URL, in webView: WKWebView) {
        // about:blank 是初始空文档，在上面注入会让脚本白白跑一次
        // （脚本往往在这时就把「已初始化」标志置上，导致真实页面里被自己的防重逻辑挡掉）
        // A main-frame navigation to a new document invalidates XHR
        // responses still in flight for the previous one, including
        // about:blank. A fragment-only (anchor) navigation keeps the
        // same document — and its callbacks — so it must not bump.
        // A same-URL reload also compares equal here and does not
        // bump; that is safe because request IDs are random and the
        // reloaded document's callback registry has no entry for the
        // old ID, so a late response dispatches to nothing.
        if !Self.isSameDocumentURL(url, webView.url) {
            navigationGeneration += 1
        }
        let controller = webView.configuration.userContentController
        // Always clear the previous page's scripts first, including for
        // about:blank: returning early here left the last page's user
        // scripts installed, so they ran again in the blank document.
        controller.removeAllUserScripts()
        if url.absoluteString == "about:blank" {
            installedScriptIDs = []
            return
        }

        let matched = store.scripts(for: url)
        installedScriptIDs = Set(matched.map(\.id))
        guard !matched.isEmpty else { return }

        for script in matched {
            let source = makeSource(for: script)
            let userScript: WKUserScript
            switch script.runAt {
            case .documentStart:
                userScript = WKUserScript(source: source,
                                          injectionTime: .atDocumentStart,
                                          forMainFrameOnly: true,
                                          in: .page)
            case .documentEnd:
                userScript = WKUserScript(source: source,
                                          injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true,
                                          in: .page)
            case .documentIdle:
                // idle 没有对应时机：document-end 之后用 requestIdleCallback 再推一拍
                let wrapped = """
                (function(){
                  var run = function(){ \(source) };
                  if (window.requestIdleCallback) { requestIdleCallback(function(){ run(); }); }
                  else { setTimeout(run, 0); }
                })();
                """
                userScript = WKUserScript(source: wrapped,
                                          injectionTime: .atDocumentEnd,
                                          forMainFrameOnly: true,
                                          in: .page)
            }
            controller.addUserScript(userScript)
        }
    }

    /// 生成「GM 桥 + 用户脚本」的完整源码
    private func makeSource(for script: LNUserscript) -> String {
        let id = script.id.uuidString
        let token: String
        if let existing = bridgeTokens[script.id] {
            token = existing
        } else {
            token = UUID().uuidString + UUID().uuidString
            bridgeTokens[script.id] = token
        }
        let storeLiteral = store.gmStoreLiteral(scriptID: script.id)
        let name = Self.jsonString(script.name)
        let version = Self.jsonString(script.version)
        let namespace = Self.jsonString(script.namespace)

        return """
        (function(){
        var __lnId = \(Self.jsonString(id));
        var __lnToken = \(Self.jsonString(token));
        var __lnSourceTag = \(Self.jsonString(Self.sourceTag(id)));
        var __lnBridge = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Self.messageHandlerName)) || null;
        function __lnPost(payload){
          try {
            if (__lnBridge) { payload.token = __lnToken; __lnBridge.postMessage(payload); }
          } catch (e) {}
        }
        var __gmStore = \(storeLiteral);
        function GM_getValue(key, defaultValue){
          key = String(key);
          return Object.prototype.hasOwnProperty.call(__gmStore, key) ? __gmStore[key] : defaultValue;
        }
        function GM_setValue(key, value){
          key = String(key);
          __gmStore[key] = value;
          var json = '';
          try { json = JSON.stringify(value); } catch (e) { json = 'null'; }
          __lnPost({op:'setValue', script:__lnId, key:key, json:json});
        }
        function GM_deleteValue(key){
          key = String(key);
          delete __gmStore[key];
          __lnPost({op:'deleteValue', script:__lnId, key:key});
        }
        function GM_listValues(){ return Object.keys(__gmStore); }
        function GM_addStyle(css){
          var style = document.createElement('style');
          style.textContent = String(css);
          (document.head || document.documentElement).appendChild(style);
          return style;
        }
        function GM_log(){
          try {
            var args = ['[userscript]'].concat([].slice.call(arguments));
            console.log.apply(console, args);
          } catch (e) {}
        }
        // One dispatcher + callback registry shared by every injected
        // script. Previously each script assigned its own
        // `window.__lnXHR` closing over its own callback table, so the
        // last script injected overwrote the dispatcher and earlier
        // scripts' GM_xmlhttpRequest callbacks never fired. The first
        // script installs the dispatcher (non-writable, non-enumerable,
        // under a per-session random name page JS cannot guess or
        // pre-plant); later scripts reuse its registry. Redefinition
        // attempts by later scripts — or by the page — fail silently.
        var __lnXhrName = \(Self.jsonString(xhrCallbackName));
        var __lnXhrCallbacks = null;
        try {
          var __lnExisting = window[__lnXhrName];
          if (__lnExisting && __lnExisting.__lnCallbacks) {
            __lnXhrCallbacks = __lnExisting.__lnCallbacks;
          } else {
            __lnXhrCallbacks = Object.create(null);
            var __lnDispatch = function(reqId, payload){
              var details = __lnXhrCallbacks[reqId];
              if (!details) { return; }
              delete __lnXhrCallbacks[reqId];
              try {
                if (payload && payload.error) {
                  if (details.onerror) { details.onerror(payload); }
                } else {
                  if (details.onload) { details.onload(payload); }
                  if (details.onreadystatechange) { details.onreadystatechange(payload); }
                }
              } catch (e) {}
            };
            __lnDispatch.__lnCallbacks = __lnXhrCallbacks;
            Object.defineProperty(window, __lnXhrName, {
              value: __lnDispatch, writable: false, configurable: false, enumerable: false
            });
            // Back/forward-cache restore: callbacks registered by the
            // pre-navigation document must not fire into the restored
            // one (native side drops those responses too); clear the
            // registry so they cannot accumulate or be replayed.
            window.addEventListener('pageshow', function(ev){
              if (ev && ev.persisted) {
                for (var k in __lnXhrCallbacks) { delete __lnXhrCallbacks[k]; }
              }
            });
          }
        } catch (e) {
          if (!__lnXhrCallbacks) { __lnXhrCallbacks = Object.create(null); }
        }
        var __lnXhrSeq = 0;
        function GM_xmlhttpRequest(details){
          details = details || {};
          // Unique across scripts sharing the registry, not just within
          // this closure (seq + timestamp alone collided between scripts).
          var reqId = 'r' + (++__lnXhrSeq) + '_' + Date.now() + '_' +
                      Math.random().toString(36).slice(2) + Math.random().toString(36).slice(2);
          __lnXhrCallbacks[reqId] = details;
          __lnPost({
            op:'xhr',
            script:__lnId,
            reqId:reqId,
            method:(details.method || 'GET'),
            url:String(details.url || ''),
            headers:details.headers || {},
            data:(details.data == null ? null : String(details.data)),
            timeout:(Number(details.timeout) || 0)
          });
          return { abort: function(){ __lnPost({op:'xhrAbort', script:__lnId, reqId:reqId}); } };
        }
        function GM_notification(details){
          try { console.log('[userscript] notification: ' + ((details && details.text) || '')); } catch (e) {}
        }
        function GM_getResourceText(){ return null; }
        function GM_getResourceURL(){ return null; }
        function GM_registerMenuCommand(){ }
        var unsafeWindow = window;
        var GM_info = {
          scriptHandler: 'Legado iOS',
          version: '1.0',
          script: { name: \(name), version: \(version), namespace: \(namespace) }
        };

        // ===== document.body 兜底 =====
        // 不少脚本在 document-start 阶段就直接建 UI（document.body.appendChild(...)），
        // 但这一刻解析器还没创建 <body>，body 为 null，脚本抛
        // "null is not an object (evaluating 'document.body.appendChild')"，
        // 而它通常已经把「已初始化」标志置为 true，后续注入全被自己的防重逻辑挡掉，UI 永远出不来。
        //
        // 这里在 body 为 null 期间把 document.body 指向 documentElement：
        // 脚本创建的浮层会挂在 <html> 下，position:fixed 定位照常生效；
        // 真实 body 一出现就自动撤掉劫持，之后一切走原生行为。
        try {
          if (!document.body && document.documentElement) {
            var __lnDocEl = document.documentElement;
            var __lnBodyDesc = Object.getOwnPropertyDescriptor(Document.prototype, 'body');
            if (!__lnBodyDesc && typeof HTMLDocument !== 'undefined') {
              __lnBodyDesc = Object.getOwnPropertyDescriptor(HTMLDocument.prototype, 'body');
            }
            var __lnRealBody = function () {
              try {
                if (__lnBodyDesc && __lnBodyDesc.get) { return __lnBodyDesc.get.call(document); }
                return document.querySelector('body');
              } catch (e) { return null; }
            };
            var __lnBodyHijacked = true;
            Object.defineProperty(document, 'body', {
              configurable: true,
              get: function () {
                var real = __lnRealBody();
                if (real) {
                  if (__lnBodyHijacked) {
                    __lnBodyHijacked = false;
                    try { delete document.body; } catch (e) {}
                  }
                  return real;
                }
                return __lnDocEl;
              },
              set: function () {
                // 页面自己给 body 赋值时立刻还原，交回原生行为
                try { delete document.body; } catch (e) {}
              }
            });
            __lnPost({ op: 'log', script: __lnId, message: '[运行时] document-start 阶段 body 尚未创建，已临时代理 document.body' });
          }
        } catch (e) {}

        // ===== 控制台桥接 =====
        // 脚本自己的 console.log 会被收进 App 的「运行日志」。油猴脚本通常把关键诊断
        // （平台判断、命中哪个分支、为什么跳过）打在 console 里，接出来就能直接看。
        try {
          if (!window.__lnConsoleBridged) {
            window.__lnConsoleBridged = true;
            // 限流：页面自己的日志可能很密，每秒最多转发 20 条，防止把主线程压住
            var __lnLogWindowStart = 0;
            var __lnLogBudget = 0;
            ['log', 'info', 'warn', 'error'].forEach(function (level) {
              var original = console[level];
              console[level] = function () {
                try {
                  var now = Date.now();
                  if (now - __lnLogWindowStart > 1000) { __lnLogWindowStart = now; __lnLogBudget = 0; }
                  if (__lnLogBudget < 20) {
                    __lnLogBudget++;
                    var parts = [];
                    for (var i = 0; i < arguments.length; i++) {
                      var arg = arguments[i];
                      var text;
                      try { text = (arg && typeof arg === 'object') ? JSON.stringify(arg) : String(arg); }
                      catch (e) { text = String(arg); }
                      parts.push(text);
                    }
                    var message = parts.join(' ').slice(0, 1600);
                    if (message) { __lnPost({ op: 'console', script: __lnId, level: level, message: message }); }
                  }
                } catch (e) {}
                try { if (original) { original.apply(console, arguments); } } catch (e) {}
              };
            });
          }
        } catch (e) {}

        // ===== 异步阶段的错误 =====
        // 顶层代码在下面的 try 里，但 DOMContentLoaded / setTimeout 回调里抛的错抓不到，
        // 那恰恰是「注入了却不出控件」最常见的位置。
        // 有 //# sourceURL 标记的认作脚本自己的错；认不出来的也记下来（标 [页面侧错误]），
        // 去重 + 上限 60 条，避免被页面本身的报错刷屏。
        try {
          var __lnSeenErrors = Object.create(null);
          var __lnSeenCount = 0;
          var __lnClaim = function (raw) {
            var filename = (raw && raw.filename) || '';
            var stack = (raw && raw.error && raw.error.stack) || '';
            var ours = (filename + stack).indexOf(__lnSourceTag) !== -1;
            return ours;
          };
          window.addEventListener('error', function (ev) {
            try {
              var message = (ev && ev.message) || '';
              var stack = (ev && ev.error && ev.error.stack) || '';
              if (!message && !stack) { return; }
              var key = message.slice(0, 120) + '|' + ((ev && ev.lineno) || 0);
              if (__lnSeenErrors[key] || __lnSeenCount > 60) { return; }
              __lnSeenErrors[key] = true;
              __lnSeenCount++;
              var prefix = __lnClaim(ev) ? '' : '[页面侧错误] ';
              __lnPost({
                op: 'error',
                script: __lnId,
                message: prefix + message + '\\n@ ' + ((ev && ev.filename) || '') + ':' + ((ev && ev.lineno) || 0) + '\\n' + stack
              });
            } catch (e) {}
          });
          window.addEventListener('unhandledrejection', function (ev) {
            try {
              var reason = ev && ev.reason;
              var stack = (reason && reason.stack) || String(reason || '');
              if (!stack) { return; }
              var key = 'rej|' + stack.slice(0, 120);
              if (__lnSeenErrors[key] || __lnSeenCount > 60) { return; }
              __lnSeenErrors[key] = true;
              __lnSeenCount++;
              __lnPost({ op: 'error', script: __lnId, message: 'Promise 未捕获:\\n' + stack });
            } catch (e) {}
          });
        } catch (e) {}

        // ===== 用户脚本正文 =====
        // 包一层 try：脚本顶层代码抛错时整段静默死掉，用户只会看到「控件没出来」，
        // 这里把错误回传给原生，脚本详情页能直接看到原因。
        try {
        \(script.code)
        __lnPost({op:'loaded', script:__lnId});
        } catch (__lnErr) {
          try {
            var __lnMsg = '';
            try { __lnMsg = String(__lnErr && (__lnErr.stack || __lnErr.message) || __lnErr); }
            catch (e2) { __lnMsg = '[无法读取错误信息]'; }
            __lnPost({op:'error', script:__lnId, message:__lnMsg});
          } catch (e) {}
        }
        })();
        //# sourceURL=\(Self.sourceTag(id))
        """
    }

    /// Same URL ignoring the fragment (anchor navigation / reload).
    private static func isSameDocumentURL(_ lhs: URL, _ rhs: URL?) -> Bool {
        guard let rhs else { return false }
        func stripped(_ url: URL) -> String {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            else { return url.absoluteString }
            components.fragment = nil
            return components.string ?? url.absoluteString
        }
        return stripped(lhs) == stripped(rhs)
    }

    /// 单个脚本的 sourceURL 标记，用于把异步错误认领回具体脚本
    nonisolated static func sourceTag(_ id: String) -> String {
        "ln-userscript-" + id + ".js"
    }

    private static func jsonString(_ value: String) -> String {
        LNUserscriptStore.jsonString(value)
    }

    // MARK: - GM 消息处理

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let op = body["op"] as? String else { return }

        let scriptID = (body["script"] as? String).flatMap { UUID(uuidString: $0) }

        // Source validation: the message must carry the per-script
        // bridge token that only that script's injected closure knows
        // (a bare script UUID is not proof — page JS or another script
        // could learn it), the claimed script must exist and be enabled,
        // and the sending frame must be either the main frame this script
        // was injected into (covers SPA path changes after injection), or
        // a frame whose URL matches the script's @match/@include (covers
        // matching subframes and back/forward-cache restores). Everything
        // else — ordinary page JS, cross-origin iframes, forged script
        // IDs — is dropped.
        guard let scriptID,
              let script = store.scripts.first(where: { $0.id == scriptID && $0.isEnabled }),
              let expectedToken = bridgeTokens[scriptID],
              let providedToken = body["token"] as? String,
              providedToken == expectedToken
        else { return }
        let frame = message.frameInfo
        let frameURL = frame.request.url
        let fromInstalledMainFrame = frame.isMainFrame && installedScriptIDs.contains(scriptID)
        let fromMatchingFrame = frameURL.map { LNUserscriptMatcher.shouldInject(script, into: $0) } ?? false
        guard fromInstalledMainFrame || fromMatchingFrame else { return }

        switch op {
        case "setValue":
            guard let key = body["key"] as? String,
                  let json = body["json"] as? String else { return }
            store.setGMValue(scriptID: scriptID, key: key, json: json)

        case "deleteValue":
            guard let key = body["key"] as? String else { return }
            store.deleteGMValue(scriptID: scriptID, key: key)

        case "xhr":
            performXHR(body, script: script, frameURL: frameURL)

        case "xhrAbort":
            // P2 不做请求中断（请求通常很快），忽略
            break

        case "log":
            if let text = body["message"] as? String {
                print("[userscript] \(text)")
                LNUserscriptLog.shared.record(scriptID: scriptID, name: name(for: scriptID), message: text, isError: false)
            }

        case "console":
            let level = body["level"] as? String ?? "log"
            let text = body["message"] as? String ?? ""
            if !text.isEmpty {
                LNUserscriptLog.shared.record(scriptID: scriptID, name: name(for: scriptID),
                                              message: text, isError: level == "error",
                                              isConsole: true)
            }

        case "loaded":
            LNUserscriptLog.shared.record(scriptID: scriptID, name: name(for: scriptID),
                                          message: "已注入并执行（\(host)）", isError: false)

        case "error":
            let text = body["message"] as? String ?? "未知错误"
            LNUserscriptLog.shared.record(scriptID: scriptID, name: name(for: scriptID),
                                          message: text, isError: true)

        default:
            break
        }
    }

    private var host: String {
        webView?.url?.host ?? "当前页面"
    }

    private func name(for scriptID: UUID) -> String {
        store.scripts.first(where: { $0.id == scriptID })?.name ?? "脚本"
    }

    /// 代替页面发请求：WKWebView 里的 fetch 受同源策略限制，
    /// GM_xmlhttpRequest 必须走原生 URLSession 才能跨域。
    private func performXHR(_ body: [String: Any], script: LNUserscript, frameURL: URL?) {
        // The document generation this request belongs to; responses
        // are dropped if the user navigates before they arrive.
        let generation = navigationGeneration
        guard let reqId = body["reqId"] as? String,
              let urlString = body["url"] as? String,
              let url = URL(string: urlString) else { return }

        // Only http(s): never let the bridge read file:/data: or other
        // schemes through URLSession on a page's behalf.
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let targetHost = url.host?.lowercased(), !targetHost.isEmpty else {
            deliverXHRError(reqId: reqId, generation: generation, message: "GM_xmlhttpRequest 只允许 http/https 地址")
            return
        }
        // @connect allowlist, when the script declares one. The frame's own
        // host stays allowed: same-origin requests are ones the page could
        // make itself, and many scripts declare @connect only for their
        // cross-origin API while still fetching same-origin endpoints.
        let connects = Self.declaredConnects(for: script)
        if !connects.isEmpty,
           targetHost != frameURL?.host?.lowercased(),
           !connects.contains(where: { Self.connectEntry($0, allows: targetHost) }) {
            deliverXHRError(reqId: reqId, generation: generation, message: "GM_xmlhttpRequest 目标域名不在脚本 @connect 白名单内：\(targetHost)")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = (body["method"] as? String ?? "GET").uppercased()
        if let headers = body["headers"] as? [String: String] {
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let data = body["data"] as? String, !data.isEmpty {
            request.httpBody = data.data(using: .utf8)
        }
        if let timeout = body["timeout"] as? Double, timeout > 0 {
            request.timeoutInterval = timeout / 1000.0
        }

        // 用 async/await 而不是 dataTask 闭包：回调天然回到 MainActor，
        // 可以直接操作 webView，不会触发 Swift 6 的跨隔离捕获检查。
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Stream the body and abort past the cap instead of loading
                // an unbounded response into memory.
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                if response.expectedContentLength > Int64(Self.maxXHRResponseBytes) {
                    throw URLError(.dataLengthExceedsMaximum)
                }
                var data = Data()
                if response.expectedContentLength > 0 {
                    data.reserveCapacity(Int(response.expectedContentLength))
                }
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > Self.maxXHRResponseBytes {
                        throw URLError(.dataLengthExceedsMaximum)
                    }
                }
                let http = response as? HTTPURLResponse
                let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
                var payload: [String: Any] = [
                    "readyState": 4,
                    "status": http?.statusCode ?? 0,
                    "statusText": Self.statusText(http?.statusCode ?? 0),
                    "responseText": text,
                    "finalUrl": http?.url?.absoluteString ?? urlString,
                ]
                if let headers = http?.allHeaderFields {
                    var flattened: [String: String] = [:]
                    for (key, value) in headers {
                        flattened["\(key)"] = "\(value)"
                    }
                    payload["responseHeaders"] = flattened
                }
                self.deliverXHR(reqId: reqId, generation: generation, payload: payload)
            } catch {
                self.deliverXHR(reqId: reqId, generation: generation, payload: [
                    "readyState": 4,
                    "status": 0,
                    "statusText": "",
                    "responseText": "",
                    "error": error.localizedDescription,
                ])
            }
        }
    }

    private func deliverXHRError(reqId: String, generation: Int, message: String) {
        deliverXHR(reqId: reqId, generation: generation, payload: [
            "readyState": 4,
            "status": 0,
            "statusText": "",
            "responseText": "",
            "error": message,
        ])
    }

    /// @connect entries declared by the script. Newly imported scripts
    /// carry them in `connects`; scripts stored before that field existed
    /// may still have the header inside `code`, so fall back to scanning
    /// comment lines there. Empty means "not declared" = unrestricted
    /// (beyond the source validation in the message handler).
    private static func declaredConnects(for script: LNUserscript) -> [String] {
        if let connects = script.connects, !connects.isEmpty { return connects }
        var entries: [String] = []
        for rawLine in script.code.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("//"), let range = line.range(of: "@connect") else { continue }
            let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if let entry = value.split(whereSeparator: { $0.isWhitespace }).first {
                entries.append(String(entry))
            }
        }
        return entries
    }

    /// One @connect entry vs a target host. Entries may be `*`,
    /// `example.com` (that host and its subdomains), `*.example.com`,
    /// or carry a scheme/port/path, which are ignored.
    private static func connectEntry(_ entry: String, allows host: String) -> Bool {
        var value = entry.trimmingCharacters(in: .whitespaces).lowercased()
        if value == "*" { return true }
        if let range = value.range(of: "://") { value = String(value[range.upperBound...]) }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        if let colon = value.lastIndex(of: ":"), !value.hasSuffix("]") {
            value = String(value[..<colon])
        }
        if value.hasPrefix("*.") { value = String(value.dropFirst(2)) }
        if value.hasPrefix("["), value.hasSuffix("]") { value = String(value.dropFirst().dropLast()) }
        guard !value.isEmpty else { return false }
        return host == value || host.hasSuffix("." + value)
    }

    private func deliverXHR(reqId: String, generation: Int, payload: [String: Any]) {
        guard let webView else { return }
        // The requesting document is gone (user navigated): drop the
        // response instead of evaluating it into whatever page is
        // loaded now.
        guard generation == navigationGeneration else { return }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let safeId = Self.jsonString(reqId)
        let safeName = Self.jsonString(xhrCallbackName)
        let script = "window[\(safeName)] && window[\(safeName)](\(safeId), \(json));"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private static func statusText(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 500: return "Internal Server Error"
        default: return ""
        }
    }
}
