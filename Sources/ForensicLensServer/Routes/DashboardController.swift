import Vapor

/// `GET /dashboard`: the review dashboard's page and the files it loads.
///
/// These need no API key, since a browser can't send one when it opens a
/// page. They're the same static files for everyone and hold no data:
/// everything the page shows comes from the batch endpoints, which do need
/// the key, and the page asks for it.
struct DashboardController: Sendable {
    func register(on routes: any RoutesBuilder) {
        routes.get("dashboard") { _ in DashboardAsset.page.response }
        routes.get("dashboard", ":file") { request in
            let name = request.parameters.get("file") ?? ""
            guard let asset = DashboardAsset.files[name] else {
                throw APIError(status: .notFound, code: "not_found", message: "the dashboard has no file \"\(name)\"")
            }
            return asset.response
        }
    }
}
