import Foundation
import Observation
import WebKit

/// 웹 탐색 팝업 가드 (2026-12-23, 사용자: PopupGuard 사파리 확장 기능을 iRayer 맥·아이폰 웹 탐색에 넣되, 코드는 공유하지 않고 iRayer 에 모두 내장).
/// - 새 창을 여는 모든 경로를 막고 주소만 모은다: window.open · document.open 3인자 · target 이 새 창인 링크·폼
///   (사용자의 실제 클릭, 스크립트 click()·dispatchEvent·submit() 모두) · about:blank 로 열고 나중에 주소를 넣는 패턴.
///   막은 창 대신 가짜 창을 돌려준다 (null 을 받으면 "팝업 차단됨" 이라며 페이지째 광고로 보내는 사이트가 있어서).
/// - 페이지 쪽 스크립트(pageScript)는 PopupGuard/Extension/inject.js 를 그대로 옮긴 것 (이름표만 __irayer_popupguard_*).
///   PopupGuard 를 고치면 여기도 옮겨 적는다 (Ai/iRayer.md "팝업 가드").
/// - 확장의 relay.js·background.js 자리: 앱 전용 스크립트 세계(WKContentWorld)의 relayScript 가 포트로 받아 앱(WKScriptMessageHandler)으로 넘긴다.
///   그 세계에만 메시지 처리기를 달아서 페이지 스크립트는 앱에 직접 보내지 못한다.
/// - 허용은 광고 차단 규칙 글의 줄 (iCloud 로 맥·아이폰·아이패드가 같이 씀):
///   `사이트$popup`    이 사이트(하위 도메인 포함)에서 여는 팝업을 모두 허용 (이 사이트에는 가드를 넣지 않는다)
///   `사이트$popup-to` 어느 사이트에서든 이 사이트로 여는 팝업 허용 (진짜 창 → 웹 탐색이 같은 화면에서 연다)
///   예외(@@) 사이트와 "팝업 차단" 을 끈 때도 넣지 않는다.
/// - 스크립트는 바뀔 수 없으므로 본 페이지로 이동할 때마다 그 사이트에 맞게 다시 단다 (다른 스크립트는 그대로).
@MainActor
@Observable
final class WebPopupGuard {
    /// 이 페이지에서 막은 팝업 하나 (같은 주소는 한 줄로 합치고 횟수를 센다)
    struct Entry: Identifiable, Equatable {
        let id: String
        var url: String
        var kind: String
        var count = 1
        var time = Date()
    }

    /// 지금 페이지에서 막은 팝업 (최근 것이 위, 최대 200)
    private(set) var blocked: [Entry] = []

    @ObservationIgnored private weak var controller: WKUserContentController?
    /// 막은 목록이 속한 페이지 (같은 페이지를 새로고침하면 그대로)
    @ObservationIgnored private var page: String?

    static let world = WKContentWorld.world(name: "iRayerPopupGuard")
    private static let handlerName = "irayerPopupGuard"
    private static let marker = "/* irayer-popup-guard */"

    init(controller: WKUserContentController) {
        self.controller = controller
        controller.add(Handler(self), contentWorld: Self.world, name: Self.handlerName)
    }

    // MARK: - 규칙

    /// `host$popup` · `host$popup-to` 줄인지 (광고 차단 변환에서는 뺀다)
    static func isRule(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.hasSuffix("$popup") || line.hasSuffix("$popup-to")
    }

    /// 규칙 글에서 (팝업 허용 사이트, 팝업으로 열어도 되는 사이트)
    static func rules(_ text: String) -> (sites: [String], targets: [String]) {
        var sites: [String] = [], targets: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("!"), isRule(line), let range = line.range(of: "$popup") else { continue }
            let host = normalize(String(line[..<range.lowerBound]))
            guard !host.isEmpty else { continue }
            if line.hasSuffix("$popup-to") { targets.append(host) } else { sites.append(host) }
        }
        return (sites, targets)
    }

    /// 사이트 이름만: `||`·스킴·경로·포트·www 를 떼고 소문자 (PopupGuard options.js 의 normalize 와 같음)
    static func normalize(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "||", with: "")
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { $0 != "/" && $0 != "^" && $0 != ":" && $0 != "?" && $0 != "#" })
        if s.hasPrefix("www.") { s.removeFirst(4) }
        return s
    }

    static func matches(_ host: String?, _ list: [String]) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return list.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// 이 사이트에서 팝업을 허용했는지 (`$popup`)
    static func siteAllowed(_ url: URL?) -> Bool {
        matches(url?.host(), AdBlock.shared.popupAllowSites)
    }

    /// 이 주소의 페이지에 가드를 넣는지
    static func guards(_ url: URL?) -> Bool {
        AdBlock.shared.fakePopups && !AdBlock.shared.isException(url) && !siteAllowed(url)
    }

    /// 이 사이트의 팝업 허용을 켜고 끈다 (규칙 글에 `사이트$popup` 줄을 넣거나 뺀다 → iCloud 로 다른 기기에도)
    static func setSiteAllowed(_ url: URL?, _ on: Bool) {
        guard let host = url?.host() else { return }
        let site = normalize(host)
        guard !site.isEmpty else { return }
        var lines = AdBlock.shared.text.components(separatedBy: "\n")
        // 이 사이트(또는 이 사이트를 덮는 상위 사이트)의 `$popup` 줄을 뺀다
        lines.removeAll { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasSuffix("$popup"), let r = t.range(of: "$popup") else { return false }
            let h = normalize(String(t[..<r.lowerBound]))
            return site == h || site.hasSuffix("." + h)
        }
        if on {
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines.append(site + "$popup")
        }
        AdBlock.shared.update(text: lines.joined(separator: "\n"))
    }

    // MARK: - 스크립트

    /// 본 페이지를 그 주소로 옮기기 직전에: 사이트에 맞게 가드를 넣거나 빼고, 다른 페이지로 가면 막은 목록을 비운다
    func update(for url: URL?) {
        let key = url.map(Self.withoutFragment)
        if key != page { blocked = [] }
        page = key
        guard let controller else { return }
        // 바뀜 (2026-12-23, 사용자: 뒤로 가면 늘 새로 불러온다): 바뀐 게 없으면 스크립트를 건드리지 않는다
        // (이동할 때마다 뺐다 다시 달면 쓸데없이 글 상자가 바뀐다)
        let targets = AdBlock.shared.popupAllowTargets
        let wanted: String? = Self.guards(url) ? targets.joined(separator: ",") : nil
        let installed = controller.userScripts.contains { $0.source.hasPrefix(Self.marker) }
        if wanted == installedTargets, installed == (wanted != nil) { return }
        installedTargets = wanted
        let others = controller.userScripts.filter { !$0.source.hasPrefix(Self.marker) }
        controller.removeAllUserScripts()
        others.forEach(controller.addUserScript)
        guard wanted != nil else { return }
        controller.addUserScript(Self.relayScript(targets: targets))
        controller.addUserScript(Self.pageScriptObject)
    }

    /// 지금 달아 둔 가드의 허용 목록 (nil = 가드 없음)
    @ObservationIgnored private var installedTargets: String?

    func clear() { blocked = [] }

    /// 메뉴에 보일 글: 사이트 + 경로 (길면 자름), 여러 번이면 ×횟수
    static func label(_ entry: Entry) -> String {
        var text = entry.url
        if let url = URL(string: entry.url), let host = url.host() {
            text = host + (url.path().count > 1 ? url.path() : "")
        }
        if text.count > 60 { text = text.prefix(60) + "…" }
        return entry.count > 1 ? "\(text) ×\(entry.count)" : text
    }

    func remove(_ id: String) { blocked.removeAll { $0.id == id } }

    private static func withoutFragment(_ url: URL) -> String {
        url.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? url.absoluteString
    }

    /// relay 가 넘긴 막은 기록 (PopupGuard background.js 의 addEntry 와 같음)
    fileprivate func receive(_ body: Any) {
        guard let msg = body as? [String: Any], msg["type"] as? String == "blocked",
              let id = msg["id"] as? String, let url = msg["url"] as? String else { return }
        let kind = (msg["kind"] as? String) ?? "window.open"
        // about:blank 로 열었다가 주소를 넣은 경우: 앞의 기록을 새 주소로 바꾼다. 허용 도메인이라 진짜로 열었으면 기록만 지운다
        if msg["update"] as? Bool == true { blocked.removeAll { $0.id == id } }
        if msg["allowed"] as? Bool == true { return }
        if url != "about:blank", let index = blocked.firstIndex(where: { $0.url == url }) {
            var entry = blocked.remove(at: index)
            entry.count += 1
            entry.time = .now
            blocked.insert(entry, at: 0)
        } else {
            blocked.insert(Entry(id: String(id.prefix(64)), url: String(url.prefix(4096)), kind: String(kind.prefix(32))), at: 0)
        }
        if blocked.count > 200 { blocked.removeLast(blocked.count - 200) }
    }

    /// 메시지 처리기는 글 상자가 강하게 잡으므로 가드는 약하게 잡는다
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var owner: WebPopupGuard?
        init(_ owner: WebPopupGuard) { self.owner = owner }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body
            MainActor.assumeIsolated { owner?.receive(body) }
        }
    }

    /// 앱 세계에서 도는 중계 (PopupGuard relay.js 자리): 포트를 받아 ack·허용 목록을 보내고, 막은 기록을 앱으로 넘긴다
    private static func relayScript(targets: [String]) -> WKUserScript {
        let json = (try? JSONSerialization.data(withJSONObject: targets)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let source = marker + """
        (() => {
          const allowTargets = \(json);
          const post = (m) => { try { window.webkit.messageHandlers.\(handlerName).postMessage(m); } catch (e) {} };
          const onPortMessage = (e) => {
            let d; try { d = JSON.parse(e.data); } catch (_) { return; }
            if (!d || d.type !== 'blocked' || typeof d.id !== 'string' || typeof d.url !== 'string') return;
            post({ type: 'blocked', id: d.id.slice(0, 64), url: d.url.slice(0, 4096), kind: String(d.kind || 'window.open').slice(0, 32),
                   update: d.update === true, allowed: d.allowed === true });
          };
          window.addEventListener('message', (e) => {
            if (e.source !== window || e.data !== '__irayer_popupguard_port__' || !e.ports || !e.ports[0]) return;
            const p = e.ports[0];
            p.onmessage = onPortMessage;
            p.postMessage(JSON.stringify({ type: 'ack' }));
            p.postMessage(JSON.stringify({ type: 'config', allowTargets }));
          });
          window.postMessage('__irayer_popupguard_hello__', '*');
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    private static let pageScriptObject = WKUserScript(source: marker + pageScript, injectionTime: .atDocumentStart,
                                                       forMainFrameOnly: false, in: .page)

    /// 페이지 세계에서 도는 가드 (PopupGuard Extension/inject.js 본체, 이름표만 iRayer 것)
    private static let pageScript = #"""
// iRayer 팝업 가드 (PopupGuard 확장 inject.js 를 iRayer 용으로 옮긴 것, 2026-12-23)
const popupGuardMain = (mode) => {
	const MARK = Symbol.for('__irayer_popupguard_installed__');

	// 페이지 스크립트가 나중에 덮어써도 영향받지 않도록 원본을 먼저 잡아둔다.
	const doc = document;
	const stringify = JSON.stringify;
	const parse = JSON.parse;
	const URL_ = URL;
	const MC = MessageChannel;
	const winPost = window.postMessage;
	let seq = 0;

	/**
	 * relay.js(ISOLATED world) 와 주고받는 통로. MessageChannel 포트를 쓴다.
	 * 문서 이벤트로 주고받으면 페이지가 document.open() 으로 문서를 통째로 바꿀 때(클라우드플레어 확인 페이지 등)
	 * document·window 의 이벤트 리스너가 모두 지워져 기록이 끊긴다. 포트는 지워지지 않는다.
	 * 포트를 window.postMessage 로 건네고, relay.js 가 ack 를 보내기 전까지 보낼 것은 쌓아 둔다.
	 * relay.js 가 늦게 뜨면 hello 를 보내오고, 그때 새 포트를 다시 건넨다.
	 */
	const HELLO = '__irayer_popupguard_hello__';
	const PORT = '__irayer_popupguard_port__';
	const outbox = [];
	let port = null;
	let allowTargets = [];

	const send = (data) => {
		const msg = stringify(data);
		if (!port) return void outbox.push(msg);
		try {
			port.postMessage(msg);
		} catch {}
	};

	const offer = () => {
		try {
			const ch = new MC();
			const mine = ch.port1;
			let acked = false;
			mine.onmessage = (e) => {
				let data;
				try {
					data = parse(e.data);
				} catch {
					return;
				}
				if (data?.type === 'ack') {
					acked = true;
					if (port) return;
					port = mine;
					for (const msg of outbox.splice(0)) mine.postMessage(msg);
					return;
				}
				// 팝업으로 열어도 되는 도메인 목록은 relay.js 가 ack 한 포트에서 온 것만 믿는다.
				// (relay.js 가 포트를 두 번 받을 수 있어 보내는 포트와 다를 수 있다. 페이지 함수에 기대지 않게 포트마다 변수로 표시)
				if (data?.type === 'config' && acked && Array.isArray(data.allowTargets)) {
					allowTargets = data.allowTargets.map((d) => String(d).toLowerCase());
				}
			};
			winPost.call(window, PORT, '*', [ch.port2]);
		} catch {}
	};
	window.addEventListener('message', (e) => {
		if (!port && e.source === window && e.data === HELLO) offer();
	});
	offer();

	/** 막은 URL 을 relay.js 로 넘긴다. */
	const report = (data) => send({ type: 'blocked', ...data });

	const resolve = (url, base) => {
		if (url == null || url === '') return 'about:blank';
		try {
			return new URL_(String(url), base).href;
		} catch {
			return String(url);
		}
	};

	/**
	 * 팝업으로 열어도 되는 도메인 (allowTargets) 인지. 어느 사이트에서든 이 도메인(하위 포함) 주소로 여는 팝업은 막지 않는다.
	 * 목록은 relay.js 가 포트로 넘겨준다. 넘겨받기 전(페이지가 막 열린 순간)에는 빈 목록이라 모두 막는다.
	 */
	const targetAllowed = (url) => {
		if (!allowTargets.length) return false;
		try {
			const host = new URL_(url).hostname.toLowerCase();
			return allowTargets.some((d) => host === d || host.endsWith(`.${d}`));
		} catch {
			return false;
		}
	};

	const newId = () => `${Date.now().toString(36)}-${(++seq).toString(36)}-${Math.random().toString(36).slice(2, 6)}`;

	/** 현재 창이 아닌 새 창(탭)을 여는 target 인지 */
	const isNewWindowTarget = (target) => {
		const t = String(target ?? '').toLowerCase();
		return t !== '' && t !== '_self' && t !== '_top' && t !== '_parent';
	};

	const block = (url, kind, base) => {
		const id = newId();
		report({ id, url: resolve(url, base), kind });
		return id;
	};

	/**
	 * 어떤 속성을 읽든, 호출하든, new 하든 에러 없이 자기 자신을 돌려주는 빈 객체.
	 * 가짜 창의 모르는 속성(document.body.appendChild 등)에 접근하다 스크립트가 죽어서
	 * 실제 URL 을 넘기는 단계까지 못 가는 것을 막는다.
	 */
	const sink = new Proxy(function () {}, {
		get: (_, key) => {
			if (key === 'then') return undefined;
			if (key === Symbol.toPrimitive || key === 'toString' || key === 'valueOf') return () => '';
			return sink;
		},
		set: () => true,
		apply: () => sink,
		construct: () => sink,
	});

	const decodeEntities = (s) => s.replace(/&amp;/gi, '&').replace(/&#x2f;/gi, '/').replace(/&#47;/g, '/');

	/** 가짜 창에 document.write 로 쓴 HTML 에서 이동할 URL 을 찾는다. (meta refresh, location 대입, iframe/링크 등) */
	const urlFromHTML = (html) => {
		const m =
			html.match(/<meta[^>]*?url\s*=\s*['"]?\s*([^"'\s>]+)/i) ||
			html.match(/location(?:\.href)?\s*=\s*["'`]([^"'`]+)/i) ||
			html.match(/location\.(?:replace|assign)\(\s*["'`]([^"'`]+)/i) ||
			html.match(/(?:src|href|action)\s*=\s*["']?(https?:\/\/[^"'\s>]+)/i) ||
			html.match(/https?:\/\/[^\s"'<>`\\]+/i);
		return m ? decodeEntities(m[1] ?? m[0]) : null;
	};

	/** 알려진 속성은 그대로, 나머지는 sink 로 응답하는 객체 */
	const tolerant = (target) =>
		new Proxy(target, {
			get: (t, key, receiver) => (key in t ? Reflect.get(t, key, receiver) : key === 'then' ? undefined : sink),
			set: (t, key, value, receiver) => {
				if (key in t) Reflect.set(t, key, value, receiver);
				return true;
			},
		});

	/**
	 * 막은 창 대신 돌려주는 가짜 창.
	 * null 을 돌려주면 "팝업 차단됨" 으로 판단하고 현재 탭을 광고로 이동시키는 스크립트가 있어서 가짜 창을 준다.
	 * about:blank 로 열고 나중에 location 을 바꾸거나 document.write 로 이동시키는 패턴이면 그 URL 로 기록을 갱신한다.
	 * openReal 이 있으면 그 URL 이 허용 도메인일 때 진짜 창을 연다.
	 */
	const fakeWindow = (id, kind, base, openReal) => {
		let closed = false;
		let written = '';
		let opened = false;
		const update = (v) => {
			const url = resolve(v, base);
			if (openReal && targetAllowed(url)) {
				// about:blank 로 열었다가 허용 도메인으로 보내는 경우: 그때 진짜 창을 열고, 목록의 about:blank 기록은 지운다.
				if (!opened) openReal(url);
				opened = true;
				report({ id, url, kind, update: true, allowed: true });
				return;
			}
			report({ id, url, kind, update: true });
		};
		const location = {
			get href() {
				return 'about:blank';
			},
			set href(v) {
				update(v);
			},
			assign: update,
			replace: update,
			reload() {},
			toString: () => 'about:blank',
		};
		const write = (...args) => {
			written += args.join('');
			const url = urlFromHTML(written);
			if (url) update(url);
		};
		const fakeDoc = tolerant({
			write,
			writeln: write,
			open() {
				return fakeDoc;
			},
			close() {},
			get location() {
				return location;
			},
			set location(v) {
				update(v);
			},
		});
		const win = tolerant({
			get closed() {
				return closed;
			},
			close() {
				closed = true;
			},
			focus() {},
			blur() {},
			postMessage() {},
			print() {},
			stop() {},
			moveTo() {},
			resizeTo() {},
			get location() {
				return location;
			},
			set location(v) {
				update(v);
			},
			get window() {
				return win;
			},
			get self() {
				return win;
			},
			document: fakeDoc,
			opener: null,
			name: '',
		});
		return win;
	};

	/** 요소의 실제 target. 자기 target 이 없으면 <base target> 을 따른다. */
	const targetOf = (el) => el.getAttribute('target') || el.ownerDocument?.querySelector('base[target]')?.getAttribute('target') || '';

	const isLink = (n) => (n?.localName === 'a' || n?.localName === 'area') && n.hasAttribute('href') && !n.hasAttribute('download');

	/** 이벤트 대상이 새 창으로 열리는 링크 안에 있으면 그 링크를 돌려준다. */
	const linkOf = (el) => {
		const a = el?.closest?.('a[href], area[href]');
		if (!isLink(a)) return null;
		return isNewWindowTarget(targetOf(a)) ? a : null;
	};

	const tryInstall = (win) => {
		try {
			if (win) install(win);
		} catch {}
	};

	/** 프레임 요소가 실제 DOM 에 들어가면 바로 그 안쪽 창에도 설치한다. */
	const scan = (node) => {
		try {
			if (!node || node.nodeType !== 1) return;
			if (/^(iframe|frame|object)$/.test(node.localName)) tryInstall(node.contentWindow);
			for (const f of node.querySelectorAll('iframe,frame,object')) tryInstall(f.contentWindow);
		} catch {}
	};

	/**
	 * 창(realm) 하나에 차단기를 설치한다.
	 * 같은 출처의 about:blank iframe 을 새로 만들어 깨끗한 window.open 을 꺼내 쓰는 우회를 막기 위해
	 * 자식 창에도 같은 함수로 설치하고, 그 보고는 이 문서를 통해 올라간다.
	 */
	const install = (win) => {
		if (win[MARK]) return;
		Object.defineProperty(win, MARK, { value: true });

		const base = () => {
			try {
				return win.document.baseURI;
			} catch {
				return doc.baseURI;
			}
		};

		// window.open
		const nativeOpen = win.open;
		const open = function (url, target, features) {
			const t = target == null || target === '' ? '_blank' : target;
			if (!isNewWindowTarget(t)) return nativeOpen.call(win, url, target, features);
			if (targetAllowed(resolve(url, base()))) return nativeOpen.call(win, url, target, features);
			const id = block(url, 'window.open', base());
			return fakeWindow(id, 'window.open', base(), (real) => nativeOpen.call(win, real, target, features));
		};
		try {
			// 페이지가 window.open 을 다시 덮어쓰거나 지우지 못하게 한다. (strict mode 에서도 에러가 나지 않도록 setter 는 무시)
			Object.defineProperty(win, 'open', { get: () => open, set() {}, enumerable: true, configurable: false });
		} catch {
			win.open = open;
		}

		// document.open(url, name, features) 는 인자가 3개면 window.open 과 같다.
		const D = win.Document.prototype;
		const nativeDocOpen = D.open;
		D.open = function (...args) {
			if (args.length >= 3) return open(args[0], args[1], args[2]);
			const result = nativeDocOpen.apply(this, args);
			arm(); // 설치가 끝난 뒤에만 불리므로 아래의 arm 을 써도 된다
			return result;
		};

		// 사용자가 실제로 클릭한 경우도 포함해 새 창으로 열리는 링크는 모두 막는다.
		// (투명 오버레이 링크와 정상 링크를 구별할 수 없으므로, 필요한 URL 은 목록에서 직접 연다)
		// 페이지 스크립트보다 먼저 등록된 window 캡처 리스너라 가장 먼저 실행된다. 셰도우 DOM 안쪽 링크는 composedPath 로 찾는다.
		const onLinkActivate = (e) => {
			if (e.type === 'auxclick' && e.button !== 1) return;
			for (const n of e.composedPath()) {
				if (!isLink(n)) continue;
				if (!isNewWindowTarget(targetOf(n)) || targetAllowed(n.href)) return;
				e.preventDefault();
				block(n.href, e.isTrusted ? 'click' : 'link', base());
				return;
			}
		};
		const onSubmit = (e) => {
			const form = e.target;
			const target = e.submitter?.getAttribute?.('formtarget') || targetOf(form);
			if (!isNewWindowTarget(target) || targetAllowed(formUrl(form))) return;
			e.preventDefault();
			block(formUrl(form), (form.method || 'get').toLowerCase() === 'get' ? 'form' : 'form(POST)', base());
		};
		// document.open() 은 window 의 리스너도 모두 지운다. 그래서 open/write 뒤마다 다시 붙인다 (같은 함수는 두 번 붙지 않는다).
		const arm = () => {
			win.addEventListener('click', onLinkActivate, true);
			win.addEventListener('auxclick', onLinkActivate, true);
			win.addEventListener('submit', onSubmit, true);
		};
		arm();

		// 문서에 붙지 않은 링크를 스크립트로 클릭시키는 경우 (이벤트가 window 까지 올라오지 않는다)
		const H = win.HTMLElement.prototype;
		const nativeClick = H.click;
		H.click = function () {
			const a = linkOf(this);
			if (a && !targetAllowed(a.href)) {
				block(a.href, 'link', base());
				return;
			}
			return nativeClick.apply(this, arguments);
		};

		const ET = win.EventTarget.prototype;
		const nativeDispatch = ET.dispatchEvent;
		ET.dispatchEvent = function (event) {
			if (event?.type === 'click') {
				const a = linkOf(this);
				if (a && !targetAllowed(a.href)) {
					block(a.href, 'link', base());
					return false;
				}
			}
			return nativeDispatch.call(this, event);
		};

		// 스크립트로 target="_blank" 폼을 제출시키는 경우
		const F = win.HTMLFormElement.prototype;
		const formUrl = (form) => {
			const method = (form.method || 'get').toLowerCase();
			if (method !== 'get') return form.action;
			try {
				const u = new URL_(form.action, base());
				u.search = new win.URLSearchParams(new win.FormData(form)).toString();
				return u.href;
			} catch {
				return form.action;
			}
		};
		for (const name of ['submit', 'requestSubmit']) {
			const native = F[name];
			if (typeof native !== 'function') continue;
			F[name] = function () {
				if (isNewWindowTarget(targetOf(this)) && !targetAllowed(formUrl(this))) {
					block(formUrl(this), (this.method || 'get').toLowerCase() === 'get' ? 'form' : 'form(POST)', base());
					return;
				}
				return native.apply(this, arguments);
			};
		}

		// 자식 프레임 창에 접근하는 순간 그 창에도 설치
		const hookGetter = (proto, prop, toWin) => {
			const d = proto && Object.getOwnPropertyDescriptor(proto, prop);
			if (!d?.get) return;
			Object.defineProperty(proto, prop, {
				...d,
				get() {
					const v = d.get.call(this);
					if (v) {
						try {
							tryInstall(toWin(v));
						} catch {}
					}
					return v;
				},
			});
		};
		for (const C of [win.HTMLIFrameElement, win.HTMLFrameElement, win.HTMLObjectElement]) {
			if (!C) continue;
			hookGetter(C.prototype, 'contentWindow', (v) => v);
			hookGetter(C.prototype, 'contentDocument', (v) => v.defaultView);
		}

		// iframe 을 DOM 에 넣은 직후 (window[0], frames[0] 처럼 getter 를 거치지 않는 접근 대비)
		const collect = (args) => {
			const out = [];
			for (const n of args) {
				if (!n || typeof n !== 'object') continue;
				if (n.nodeType === 11) out.push(...n.childNodes);
				else out.push(n);
			}
			return out;
		};
		const wrapInsert = (proto, name, argIndex) => {
			if (!proto || !Object.prototype.hasOwnProperty.call(proto, name)) return;
			const native = proto[name];
			if (typeof native !== 'function') return;
			proto[name] = function (...args) {
				const nodes = collect(argIndex == null ? args : [args[argIndex]]);
				const result = native.apply(this, args);
				for (const n of nodes) scan(n);
				return result;
			};
		};
		wrapInsert(win.Node.prototype, 'appendChild', 0);
		wrapInsert(win.Node.prototype, 'insertBefore', 0);
		wrapInsert(win.Node.prototype, 'replaceChild', 0);
		for (const C of [win.Element, win.CharacterData, win.Document, win.DocumentFragment]) {
			for (const name of ['append', 'prepend', 'after', 'before', 'replaceWith', 'replaceChildren']) wrapInsert(C?.prototype, name);
		}
		wrapInsert(win.Element.prototype, 'insertAdjacentElement', 1);

		const E = win.Element.prototype;
		const nativeAdjHTML = E.insertAdjacentHTML;
		E.insertAdjacentHTML = function (...args) {
			const parent = this.parentElement;
			const result = nativeAdjHTML.apply(this, args);
			scan(this);
			scan(parent);
			return result;
		};

		const hookHTMLSetter = (proto, prop) => {
			const d = proto && Object.getOwnPropertyDescriptor(proto, prop);
			if (!d?.set) return;
			Object.defineProperty(proto, prop, {
				...d,
				set(v) {
					const parent = this.parentElement;
					d.set.call(this, v);
					if (this.nodeType === 11) for (const n of this.children) scan(n);
					else scan(prop === 'outerHTML' ? parent : this);
				},
			});
		};
		hookHTMLSetter(E, 'innerHTML');
		hookHTMLSetter(E, 'outerHTML');
		hookHTMLSetter(win.ShadowRoot?.prototype, 'innerHTML');

		for (const name of ['write', 'writeln']) {
			const native = D[name];
			D[name] = function (...args) {
				const result = native.apply(this, args);
				arm(); // 닫힌 문서에 write 하면 document.open 이 저절로 불린다
				scan(this.documentElement);
				return result;
			};
		}

		// 파서가 직접 넣은 iframe 등 위에서 못 잡은 나머지
		try {
			new win.MutationObserver((records) => {
				for (const r of records) for (const n of r.addedNodes) scan(n);
			}).observe(win.document, { childList: true, subtree: true });
		} catch {}
	};

	tryInstall(window);

	// 어떤 방식(mode)으로 페이지에 들어왔는지, 페이지 스크립트보다 먼저였는지를 relay.js 에 알린다 (확장 메뉴의 "페이지 주입" 줄).
	const pageScripts = document.scripts.length - (document.currentScript ? 1 : 0);
	send({ type: 'status', main: `${mode}|${pageScripts === 0 ? 'early' : `late(${pageScripts})`}` });
};
popupGuardMain('world');

"""#
}
