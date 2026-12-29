import UniformTypeIdentifiers
import WebKit

/// Serves one folder of the app bundle to a web view as `netwatch://map/…`.
/// Unlike `file://`, this gives the page a real origin, which its workers and content security policy need.
final class BundledPageScheme: NSObject, WKURLSchemeHandler {
    static let name = "netwatch"
    static let page = URL(string: "netwatch://map/index.html")!

    private let folder: URL

    init(folder: URL) {
        self.folder = folder.standardizedFileURL
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let file = folder.appending(path: url.path(percentEncoded: false)).standardizedFileURL
        guard file.path.hasPrefix(folder.path + "/"), let data = try? Data(contentsOf: file) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
