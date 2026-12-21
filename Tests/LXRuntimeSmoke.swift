import Foundation
import Darwin

final class LXMockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: 200,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "application/json"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"ok":true}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@main
struct LXRuntimeSmoke {
    static func main() async {
        let script = """
        const env = lx.env
        const apiVersion = lx.version
        const hex = lx.utils.buffer.bufToString(lx.utils.buffer.from('野花🌷'), 'hex')
        const randomLength = lx.utils.crypto.randomBytes(4).length
        const scriptInfo = lx.currentScriptInfo.name + '~' + lx.currentScriptInfo.version
        lx.on(lx.EVENT_NAMES.request, async (payload) => {
          if (payload.action !== 'musicUrl') throw new Error('unsupported action')
          if (payload.info.type !== '128k') throw new Error('unexpected quality')
          return {
            url: 'https://example.com/' + payload.info.musicInfo.songmid + '.mp3',
            headers: { 'X-LX-Test': hex }
          }
        })
        lx.request('https://example.test/source-info', { headers: { 'X-Test': '1' } }, function (err, resp, body) {
          if (err) {
            lx.send(lx.EVENT_NAMES.inited, { sources: {} })
            return
          }
          const digest = lx.utils.crypto.md5(lx.currentScriptInfo.rawScript + 'salt')
          const name = [
            scriptInfo,
            env,
            apiVersion,
            String(resp.statusCode),
            String(body.ok),
            digest,
            hex,
            String(randomLength)
          ].join('|')
          setTimeout(function () {
            lx.send(lx.EVENT_NAMES.inited, {
              sources: {
                kw: { type: 'music', name: name, actions: ['musicUrl'], qualitys: ['128k'] }
              }
            })
          }, 10)
        })
        """

        do {
            let metadata = LXScriptMetadata(
                name: "runtime-smoke",
                description: "",
                version: "1.2.3",
                author: "",
                homepage: ""
            )
            let record = LXScriptRecord(
                id: UUID(),
                metadata: metadata,
                rawScript: script,
                enabled: true,
                addedAt: Date(),
                sourceURL: nil
            )
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [LXMockURLProtocol.self]
            let session = URLSession(configuration: configuration)
            let runtime = LXScriptRuntime(record: record, session: session)

            let declarations = try await runtime.initialize(timeout: 10)
            guard let kw = declarations[.kw] else {
                throw SmokeError("kw declaration missing")
            }
            guard kw.actions == ["musicUrl"],
                  kw.qualities == [.standard] else {
                throw SmokeError("kw declaration mismatch")
            }
            let expectedDigest = LXCrypto.md5Hex(script + "salt")
            let expectedHex = "e9878ee88ab1f09f8cb7"
            let expectedName = [
                "runtime-smoke~1.2.3",
                "mobile",
                "2.0.0",
                "200",
                "true",
                expectedDigest,
                expectedHex,
                "4"
            ].joined(separator: "|")
            guard kw.name == expectedName else {
                throw SmokeError("JS bridge value mismatch: \(kw.name ?? "<nil>")")
            }

            let musicInfo = #"{"songmid":"42"}"#
            let resolution = try await runtime.resolveMusicURL(
                platform: .kw,
                musicInfoJSON: musicInfo,
                quality: .standard,
                timeout: 10
            )
            guard resolution.url.absoluteString == "https://example.com/42.mp3" else {
                throw SmokeError("unexpected playback URL: \(resolution.url)")
            }
            guard resolution.headers["X-LX-Test"] == expectedHex else {
                throw SmokeError("unexpected script headers: \(resolution.headers)")
            }

            runtime.dispose()
            print("LX_RUNTIME_SMOKE_OK \(expectedDigest)")
        } catch {
            fputs("LX_RUNTIME_SMOKE_FAILED \(error)\n", stderr)
            exit(1)
        }
    }
}

struct SmokeError: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}
