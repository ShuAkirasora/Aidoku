//
//  KindleSourceImageFetcher.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — downloads illustrations that novel chapters reference by URL, with the
//  source's request modifications (referer, cookies, headers) applied.
//

import AidokuRunner
import Foundation

struct KindleSourceImageFetcher: KindleRemoteImageFetching {
    let sourceKey: String
    var retries = 2
    var timeout: TimeInterval = 30

    func fetch(_ url: URL) async throws -> Data {
        var request: URLRequest
        if let source = await SourceManager.shared.source(for: sourceKey) {
            request = await source.getModifiedImageRequest(url: url, context: nil)
        } else {
            request = URLRequest(url: url)
        }
        request.timeoutInterval = timeout

        var lastError: Error = URLError(.unknown)
        for attempt in 0...retries {
            try Task.checkCancellation()
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    lastError = URLError(.badServerResponse)
                    // client errors will not change on retry
                    if (400..<500).contains(http.statusCode) && http.statusCode != 429 { break }
                    continue
                }
                guard !data.isEmpty else {
                    lastError = URLError(.zeroByteResource)
                    continue
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
