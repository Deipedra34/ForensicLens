import Foundation
import Vapor

/// The dashboard's own files: plain HTML, CSS and JavaScript from `Assets`,
/// compiled into the executable. The server is distributed as a single
/// file (the Docker image, the release archives), so there's no folder next
/// to it to read them from.
struct DashboardAsset: Sendable {
    let bytes: [UInt8]
    let type: HTTPMediaType

    /// The page itself.
    static let page = DashboardAsset(bytes: PackageResources.index_html, type: .html)

    /// What the page loads, by file name. Only names listed here are served.
    static let files: [String: DashboardAsset] = [
        "dashboard.css": DashboardAsset(bytes: PackageResources.dashboard_css, type: .css),
        "app.js": script(PackageResources.app_js),
        "dom.js": script(PackageResources.dom_js),
        "api.js": script(PackageResources.api_js),
        "format.js": script(PackageResources.format_js),
        "uploads.js": script(PackageResources.uploads_js),
        "batch-view.js": script(PackageResources.batch_view_js),
        "table.js": script(PackageResources.table_js),
        "filters.js": script(PackageResources.filters_js),
        "report.js": script(PackageResources.report_js),
        "detail.js": script(PackageResources.detail_js),
        "file-page.js": script(PackageResources.file_page_js),
        "pnm.js": script(PackageResources.pnm_js),
        "preview.js": script(PackageResources.preview_js),
        "layers.js": script(PackageResources.layers_js),
        "stage.js": script(PackageResources.stage_js),
        "picture.js": script(PackageResources.picture_js),
        "timeline.js": script(PackageResources.timeline_js),
        "review.js": script(PackageResources.review_js),
        "compare.js": script(PackageResources.compare_js),
    ]

    private static func script(_ bytes: [UInt8]) -> DashboardAsset {
        DashboardAsset(bytes: bytes, type: HTTPMediaType(type: "text", subType: "javascript", parameters: ["charset": "utf-8"]))
    }

    var response: Response {
        var headers = HTTPHeaders()
        headers.contentType = type
        return Response(status: .ok, headers: headers, body: .init(data: Data(bytes)))
    }
}
