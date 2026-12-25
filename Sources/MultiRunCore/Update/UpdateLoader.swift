import Foundation

public protocol UpdateLoading: Sendable {
    func load(_ url: URL, maximumBytes: Int) async throws -> Data
}
public struct SystemUpdateLoader: UpdateLoading {
    private let configuration: URLSessionConfiguration
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }
    public func load(_ url: URL, maximumBytes: Int) async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = BoundedDownload(maximumBytes: maximumBytes, continuation: continuation)
            let configuration = self.configuration.copy() as! URLSessionConfiguration
            configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 300
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Multi-run", forHTTPHeaderField: "User-Agent")
            session.dataTask(with: request).resume()
            session.finishTasksAndInvalidate()
        }
    }
}
private final class BoundedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maximumBytes: Int
    private var data = Data()
    private var failure: Error?
    private let continuation: CheckedContinuation<Data, Error>
    init(maximumBytes: Int, continuation: CheckedContinuation<Data, Error>) { self.maximumBytes = maximumBytes; self.continuation = continuation }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            failure = MultiRunError(L("更新服务器没有正常响应，请检查网络后重试。", "The update server didn’t respond properly. Check your network and try again.")); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= maximumBytes else {
            failure = MultiRunError(L("更新下载超过允许的大小，已停止下载。", "The update download exceeded the size limit and was stopped.")); completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= maximumBytes - self.data.count else {
            failure = MultiRunError(L("更新下载超过允许的大小，已停止下载。", "The update download exceeded the size limit and was stopped.")); dataTask.cancel(); return
        }
        self.data.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, let original = task.originalRequest?.url, UpdateRedirectPolicy.allowed(from: original, to: url) else {
            failure = MultiRunError(L("更新服务器跳转到不可信地址，已停止下载。", "The update server redirected to an untrusted address, so the download was stopped.")); completionHandler(nil); return
        }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { continuation.resume(throwing: error) } else { continuation.resume(returning: data) }
    }
}
public struct RecordingUpdateLoader: UpdateLoading {
    private let recorder: SystemCallRecorder
    private let response: @Sendable (URL, Int) throws -> Data
    public init(recorder: SystemCallRecorder, response: @escaping @Sendable (URL, Int) throws -> Data = { _, _ in throw MultiRunError(L("测试环境没有设置更新响应。", "No update response is set in this test environment.")) }) {
        self.recorder = recorder; self.response = response
    }
    public func load(_ url: URL, maximumBytes: Int) async throws -> Data {
        recorder.record("update.download", [Log.redact(url), String(maximumBytes)])
        let data = try response(url, maximumBytes)
        guard data.count <= maximumBytes else { throw MultiRunError(L("更新下载超过允许的大小，已停止下载。", "The update download exceeded the size limit and was stopped.")) }
        return data
    }
}

public enum UpdateRedirectPolicy {
    public static func allowed(from original: URL, to url: URL) -> Bool {
        guard url.user == nil, url.password == nil, url.fragment == nil else { return false }
        if url.scheme == "https", url.port == nil || url.port == 443,
           ["github.com", "api.github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host ?? "") { return true }
        return original.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(original.host ?? "")
            && url.scheme == original.scheme && url.host == original.host && url.port == original.port
    }
}
