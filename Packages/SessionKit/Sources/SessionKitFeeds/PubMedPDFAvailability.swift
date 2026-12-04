import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit

// #5415: a PubMed paper's "PDF" badge is true only once its open-access PDF has answered. Every PMC paper used to be
// badged PDF with no check, and about a third of them are outside the open-access set, so Add fell back to the abstract
// under a "PDF" badge. The rules are here so they run on Linux; the app gives the probe its network.

/// What the list screen knows about one PubMed paper's open-access PDF in this app run.
public enum PDFAvailability: Equatable, Sendable {
    /// In this opening's check queue, or in flight: "Checking for PDF…".
    case checking
    /// The store answered 200 or 206: "PDF".
    case available
    /// The store answered 403 or 404: "Abstract only", or "Link only" with no abstract.
    case missing
    /// Any other answer, the deadline passed, or offline: "PDF may be available".
    case unknown
}

/// One check request: it returns the HTTP status only and never reads the body.
public typealias PDFStatusProbe = @Sendable (URLRequest) async throws -> Int

public enum PubMedPDFAvailability {
    /// NCBI's open-data bucket, where `PubMedPaperReader` points every PMC paper's PDF. The only host ever checked:
    /// `pmc.ncbi.nlm.nih.gov` answers automated requests with reCAPTCHA.
    public static let checkedHost = "pmc-oa-opendata.s3.amazonaws.com"

    /// The answer key for a paper whose PDF can be checked: a PubMed paper whose PDF address is on the open-data bucket.
    /// Nil for Zotero papers and PubMed papers with no PMC id, which keep today's badge and Add.
    public static func checkKey(for entry: PaperEntry) -> String? {
        guard entry.provider == .pubmed, let url = entry.pdfURL, url.scheme?.lowercased() == "https",
              url.host?.lowercased() == checkedHost else { return nil }
        return url.absoluteString
    }

    /// A one-byte ranged GET. A present PDF answers 206 (or 200 from a server that ignores Range; the probe reads only
    /// the status either way), a missing one 404 or 403.
    public static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    public static func availability(forStatus status: Int) -> PDFAvailability {
        switch status {
        case 200, 206: return .available
        case 403, 404: return .missing
        default: return .unknown
        }
    }

    /// A drawn row joins this opening's queue when its PDF can be checked, it isn't in the Library, and this app run has
    /// no answer for it yet.
    public static func needsCheck(_ entry: PaperEntry, inLibrary: Bool, answers: [String: PDFAvailability]) -> Bool {
        guard !inLibrary, let key = checkKey(for: entry) else { return false }
        return answers[key] == nil
    }

    /// One check raced against `deadline`. Nil only when the caller's task was cancelled, so no answer is recorded for a
    /// check the listener left behind; every failure that isn't a cancel is `.unknown`.
    public static func check(_ url: URL, probe: @escaping PDFStatusProbe, deadline: Duration) async -> PDFAvailability? {
        let request = request(for: url)
        let result = await withTaskGroup(of: PDFAvailability?.self) { group -> PDFAvailability? in
            group.addTask {
                do {
                    return availability(forStatus: try await probe(request))
                } catch is CancellationError {
                    return nil
                } catch {
                    return Task.isCancelled ? nil : .unknown
                }
            }
            group.addTask {
                do { try await Task.sleep(for: deadline) } catch { return nil }
                return .unknown
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return Task.isCancelled ? nil : result
    }

    /// Add fetched a PubMed paper's PDF and it failed: one check, on the listener's tap, says whether the store hasn't
    /// got it (`.missing`) or the failure was something else. Nil for a paper that can't be checked (Zotero, no PMC id).
    public static func checkAfterFailedAdd(_ entry: PaperEntry, probe: @escaping PDFStatusProbe,
                                           deadline: Duration = .seconds(10)) async -> PDFAvailability? {
        guard checkKey(for: entry) != nil, let url = entry.pdfURL else { return nil }
        return await check(url, probe: probe, deadline: deadline)
    }

    /// What that check changes on the list: only a 403 or 404 changes the badge (to Abstract only or Link only); any
    /// other answer leaves it as it was.
    public static func answerToKeep(afterFailedAdd probed: PDFAvailability?) -> PDFAvailability? {
        probed == .missing ? .missing : nil
    }
}

/// The checks of one opening of a PubMed list's screen: rows join in the order they are drawn, at most `maxConcurrent`
/// requests run at once, and at most `cap` run per opening. Everything runs inside the caller's task, so cancelling it
/// (the screen closing) starts no further check.
public struct PDFCheckQueue: Sendable {
    public let probe: PDFStatusProbe
    public let maxConcurrent: Int
    public let cap: Int
    public let deadline: Duration

    public init(probe: @escaping PDFStatusProbe, maxConcurrent: Int = 4, cap: Int = 50, deadline: Duration = .seconds(10)) {
        self.probe = probe
        self.maxConcurrent = max(1, maxConcurrent)
        self.cap = max(0, cap)
        self.deadline = deadline
    }

    /// Reads `drawn` until it finishes or the task is cancelled. `answer` gets each settled check, keyed by
    /// `PubMedPDFAvailability.checkKey`, and nil for a paper drawn after the cap: it has no answer, reads "PDF may be
    /// available", and is checked again on a later opening.
    public func run(drawn: AsyncStream<PaperEntry>, answer: @escaping @Sendable (String, PDFAvailability?) async -> Void) async {
        let probe = probe
        let deadline = deadline
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            var started = 0
            var seen: Set<String> = []
            for await entry in drawn {
                // A paper already sent gets its answer from that check.
                guard let key = PubMedPDFAvailability.checkKey(for: entry), let url = entry.pdfURL,
                      !seen.contains(key) else { continue }
                // Past the cap every arrival is answered, a repeat too: the screen marked it checking when it was
                // drawn again, and only an answer takes that mark off.
                guard started < cap else {
                    await answer(key, nil)
                    continue
                }
                seen.insert(key)
                if running >= maxConcurrent {
                    await group.next()
                    running -= 1
                }
                if Task.isCancelled { break }
                started += 1
                running += 1
                group.addTask {
                    guard let result = await PubMedPDFAvailability.check(url, probe: probe, deadline: deadline),
                          !Task.isCancelled else { return }
                    await answer(key, result)
                }
            }
        }
    }
}
