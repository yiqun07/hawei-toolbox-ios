"""Run with python3 Tests/review_permissions.py on a Mac with Xcode. No accounts or network."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "HITWHToolbox"
reviews = (root / "NativeReviews.swift").read_text()


def part(source, start, end):
    i = source.index(start)
    return source[i:source.index(end, i)]


# Compile the actual request path, model and personal review lookup with a recording transport.
# Do not instantiate URLSession or access the system keychain or user defaults.
source = "import Foundation\nimport Combine\nenum RainError: Error { case response }\n"
source += part((root / "RainAPI.swift").read_text(), "typealias RainJSON", "struct RainCourse:")
source += part((root / "RainAssessment.swift").read_text(), "enum AssessmentFailure:", "struct RainAnswer:")
source += part(reviews, "@MainActor\nfinal class CommunitySession", "    private let network")
source += """
    let network = Recorder()
    func install(_ v: String, user: RainJSON) throws { token = v; self.user = user }
"""
source += part(reviews, "    var storageAccount:", "    func deleteAccount").replace(
    'UserDefaults.standard.string(forKey: "community.userID") ?? "pending"', '"pending"')
source += "}\n" + part(reviews, "struct ReviewKind {", "private struct RatedRow:")
source += reviews[reviews.index("private func personalReview("):]
assert not any(x in source for x in ["URLSession", "SecItem", "UserDefaults"])
assert reviews.count("session.saveOwnReview(kind:") == 2
assert "if !session.operatorOnly { ratingControls" not in reviews
assert "operatorOnly" not in part(reviews, "private func rate(", "private func categories(")
assert "operatorOnly" not in part(reviews, "struct NativeReviewDetail:", "private func reviewView(")
assert "if session.admin { Button(\"删除\" + kind.name" in reviews
source += r'''
final class Recorder {
    var requests: [URLRequest] = []
    var status = 200
    func data(for req: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(req)
        precondition(req.value(forHTTPHeaderField: "X-Client") == "ios")
        precondition(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
        let result: RainJSON = ["ok":status == 200,"message":"模拟下架"]
        let response = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (try JSONSerialization.data(withJSONObject: result), response)
    }
}
@main struct Tests {
    @MainActor static func main() async throws {
        let session = CommunitySession()
        let network = session.network
        for teacher in [true, false] {
            let kind = ReviewKind(teacher: teacher)
            let endpoint = teacher ? "/api/reviews" : "/api/course-reviews"
            let field = teacher ? "teacher_id" : "course_id"
            let history = teacher ? "reviews" : "course_reviews"
            let profile: RainJSON = [history: [[field: 1, "body": "其他档案"], [field: 9, "body": "保留我的原文"]]]
            let own = try personalReview(kind: kind, target: "9", profile: profile)
            precondition(own.text("body") == "保留我的原文")
            for (admin,ops) in [(0,0),(0,1),(1,0),(1,1)] {
                try session.install("test-only",user:["id":31,"is_ops":ops,"is_admin":admin])
                for (rating,text) in [(3,""), (5,own.text("body")), (4,"修改自己的评价")] {
                    let before = network.requests.count
                    try await session.saveOwnReview(kind: kind, target: 9, stars: rating, text: text)
                    precondition(network.requests.count == before + 1)
                    let req = network.requests.last!
                    precondition(req.httpMethod == "POST" && req.url!.path == endpoint)
                    let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! RainJSON
                    precondition(Set(body.keys) == [field,"rating","body"])
                    precondition(body.text(field) == "9" && body.text("body") == text && body.text("rating") == String(rating))
                }
            }
            try session.install("test-only",user:["id":31,"is_ops":1])
            network.status = 403
            do { try await session.saveOwnReview(kind: kind, target: 9, stars: 4, text: "模拟被拒绝")
                fatalError("expected server error")
            } catch { precondition(error.localizedDescription == "模拟下架" && session.signedIn) }
            network.status = 200
            _ = try await session.request(endpoint + "/23", "DELETE")
            let n = network.requests.count
            _ = try? await session.request(kind.path + "/9", "DELETE")
            try? await session.saveOwnReview(kind: kind, target: 9, stars: 6, text: "")
            try session.install("", user: [:])
            try? await session.saveOwnReview(kind: kind, target: 9, stars: 4, text: "")
            precondition(n == network.requests.count)
            print("PASS \(endpoint) 4 role combinations, post, rerate, edit, 403, guest, moderation limits")
        }
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    test = folder / "Reviews.swift"
    test.write_text(source)
    app = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-module-cache-path",
                    str(folder / "cache"), str(test), "-o", str(app)], check=True)
    subprocess.run([str(app)], check=True)
