import Foundation

/// A size-bounded HTTP read that keeps the chunks URLSession delivers. Iterating `URLSession.AsyncBytes`
/// one byte at a time cost about 6 µs per byte (a 640 KB LaunchBox page: 5.4 s instead of 2.0 s, almost all
/// of it CPU; measured 16 Nov 2026), so the public-source and Steam downloads read through this instead.
/// `data(for:session:limit:)` never follows redirects: the redirect response itself is returned, for the
/// caller's URL checks. Overloads with `maxRedirects` and `validateURL` re-validate the initial URL and
/// every redirect hop before following it.
public enum BoundedDownload {
    public static func data(for request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let collector = Collector(limit: limit)
        let task = session.dataTask(with: request)
        task.delegate = collector
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(continuation)
                task.resume()
            }
        }, onCancel: { task.cancel() })
    }

    /// Reads an HTTP response into memory with an explicit byte cap, validating the initial URL
    /// and every HTTP 3xx redirect target up to `maxRedirects` hops.
    public static func data(for request: URLRequest, session: URLSession, limit: Int,
                            maxRedirects: Int,
                            validateURL: @escaping @Sendable (URL) -> Bool = RemoteMediaURL.isPublicHTTPS) async throws -> (Data, HTTPURLResponse) {
        guard let initialURL = request.url, validateURL(initialURL) else {
            throw URLError(.unsupportedURL)
        }
        var currentRequest = request
        var currentURL = initialURL
        for hop in 0 ... max(0, maxRedirects) {
            let (data, response) = try await Self.data(for: currentRequest, session: session, limit: limit)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if (300 ..< 400).contains(http.statusCode),
               let location = http.value(forHTTPHeaderField: "Location") {
                guard hop < maxRedirects else { throw URLError(.httpTooManyRedirects) }
                guard let target = URL(string: location, relativeTo: currentURL)?.absoluteURL,
                      validateURL(target) else {
                    throw URLError(.unsupportedURL)
                }
                var next = currentRequest
                next.url = target
                if currentURL.host?.lowercased() != target.host?.lowercased() {
                    next.setValue(nil, forHTTPHeaderField: "Authorization")
                }
                if [301, 302, 303].contains(http.statusCode),
                   let method = next.httpMethod?.uppercased(), method != "GET" && method != "HEAD" {
                    next.httpMethod = "GET"
                    next.httpBody = nil
                }
                currentRequest = next
                currentURL = target
                continue
            }
            return (data, http)
        }
        throw URLError(.httpTooManyRedirects)
    }

    /// Streams an HTTP download to a temporary file with an explicit byte cap, validating the initial
    /// URL and every HTTP redirect hop up to `maxRedirects` hops. The caller owns the returned file
    /// URL and is responsible for moving or deleting it.
    public static func download(for request: URLRequest, session: URLSession, limit: Int64,
                                maxRedirects: Int = 3,
                                validateURL: @escaping @Sendable (URL) -> Bool = RemoteMediaURL.isPublicHTTPS,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> (URL, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let initialURL = request.url, validateURL(initialURL) else {
            throw URLError(.unsupportedURL)
        }
        let collector = DownloadCollector(limit: limit, maxRedirects: max(0, maxRedirects),
                                          validateURL: validateURL, progress: progress)
        let task = session.downloadTask(with: request)
        task.delegate = collector
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(continuation)
                task.resume()
            }
        }, onCancel: { task.cancel() })
    }

    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var data = Data()
        private var response: URLResponse?
        private var failure: Error?
        private var outcome: Result<(Data, URLResponse), Error>?
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?

        init(limit: Int) { self.limit = limit }

        func start(_ continuation: CheckedContinuation<(Data, URLResponse), Error>) {
            lock.lock()
            if let outcome { lock.unlock(); continuation.resume(with: outcome); return }
            self.continuation = continuation
            lock.unlock()
        }

        private func finish(_ result: Result<(Data, URLResponse), Error>) {
            lock.lock()
            guard outcome == nil else { lock.unlock(); return }
            outcome = result
            let waiting = continuation; continuation = nil
            lock.unlock()
            waiting?.resume(with: result)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            lock.lock(); self.response = response; lock.unlock()
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            lock.lock()
            self.response = response
            let tooLong = response.expectedContentLength > Int64(limit)
            if tooLong { failure = URLError(.dataLengthExceedsMaximum) }
            lock.unlock()
            completionHandler(tooLong ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            lock.lock()
            guard failure == nil else { lock.unlock(); return }
            if data.count + chunk.count > limit {
                failure = URLError(.dataLengthExceedsMaximum)
                lock.unlock()
                dataTask.cancel()
                return
            }
            data.append(chunk)
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let failure = failure, data = data, response = response ?? task.response
            lock.unlock()
            if let failure { return finish(.failure(failure)) }
            if let error {
                let cancelled = (error as? URLError)?.code == .cancelled
                return finish(.failure(cancelled ? CancellationError() : error))
            }
            guard let response else { return finish(.failure(URLError(.badServerResponse))) }
            finish(.success((data, response)))
        }
    }

    private final class DownloadCollector: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let limit: Int64
        private let maxRedirects: Int
        private let validateURL: @Sendable (URL) -> Bool
        private let progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var redirectCount = 0
        private var failure: Error?
        private var outcome: Result<(URL, HTTPURLResponse), Error>?
        private var continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>?

        init(limit: Int64, maxRedirects: Int, validateURL: @escaping @Sendable (URL) -> Bool,
             progress: @escaping @Sendable (Double) -> Void) {
            self.limit = limit
            self.maxRedirects = maxRedirects
            self.validateURL = validateURL
            self.progress = progress
        }

        func start(_ continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>) {
            lock.lock()
            if let outcome { lock.unlock(); continuation.resume(with: outcome); return }
            self.continuation = continuation
            lock.unlock()
        }

        @discardableResult
        private func finish(_ result: Result<(URL, HTTPURLResponse), Error>) -> Bool {
            lock.lock()
            guard outcome == nil else { lock.unlock(); return false }
            outcome = result
            let waiting = continuation; continuation = nil
            lock.unlock()
            waiting?.resume(with: result)
            return true
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            lock.lock()
            guard failure == nil else { lock.unlock(); completionHandler(nil); return }
            redirectCount += 1
            if redirectCount > maxRedirects {
                failure = URLError(.httpTooManyRedirects)
                lock.unlock()
                completionHandler(nil)
                task.cancel()
                return
            }
            guard let target = request.url, validateURL(target) else {
                failure = URLError(.unsupportedURL)
                lock.unlock()
                completionHandler(nil)
                task.cancel()
                return
            }
            lock.unlock()
            var next = request
            if response.url?.host?.lowercased() != target.host?.lowercased() {
                next.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            completionHandler(next)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            lock.lock()
            guard failure == nil else { lock.unlock(); return }
            if totalBytesExpectedToWrite > limit || totalBytesWritten > limit {
                failure = URLError(.dataLengthExceedsMaximum)
                lock.unlock()
                downloadTask.cancel()
                return
            }
            lock.unlock()
            if totalBytesExpectedToWrite > 0 {
                progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            lock.lock()
            let existingFailure = failure
            lock.unlock()
            if let existingFailure {
                finish(.failure(existingFailure))
                return
            }
            guard let http = downloadTask.response as? HTTPURLResponse else {
                finish(.failure(URLError(.badServerResponse)))
                return
            }
            if http.expectedContentLength > limit {
                finish(.failure(URLError(.dataLengthExceedsMaximum)))
                return
            }
            if let finalURL = http.url, !validateURL(finalURL) {
                finish(.failure(URLError(.unsupportedURL)))
                return
            }
            let fileSize = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            if fileSize > limit {
                finish(.failure(URLError(.dataLengthExceedsMaximum)))
                return
            }
            // URLSession deletes `location` when this delegate method returns, so move it to a caller-owned temp file.
            let staged = FileManager.default.temporaryDirectory
                .appendingPathComponent("arcane-download-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: location, to: staged)
                if !finish(.success((staged, http))) {
                    try? FileManager.default.removeItem(at: staged)
                }
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let existingFailure = failure
            lock.unlock()
            if let existingFailure {
                finish(.failure(existingFailure))
                return
            }
            if let error {
                let cancelled = (error as? URLError)?.code == .cancelled
                finish(.failure(cancelled ? CancellationError() : error))
                return
            }
            finish(.failure(URLError(.badServerResponse)))
        }
    }
}
