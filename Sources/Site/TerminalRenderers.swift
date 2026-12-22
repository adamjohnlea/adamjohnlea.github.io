import Foundation
import SiteKit

/// Errors raised when SiteKit's stock markup no longer matches what the terminal renderers rewrite.
///
/// These fail the build loudly instead of silently shipping the un-themed layout.
enum TerminalRenderError: Error, CustomStringConvertible {
   case markupNotFound(marker: String, page: String)
   case fileSizeUnavailable(path: String)

   var description: String {
      switch self {
      case .markupNotFound(let marker, let page):
         return "Terminal theme: expected SiteKit markup \(marker) not found in \(page). SiteKit's HTML changed – update Sources/Site/TerminalRenderers.swift."
      case .fileSizeUnavailable(let path):
         return "Terminal theme: could not read the file size of \(path)."
      }
   }
}

// MARK: - Blog listing as `ls -la ~/blog`

/// Renders section listings, turning the chosen sections into an `ls -la` style file listing.
///
/// Every section still goes through SiteKit's `renderSectionListing`, so the head, RSS link and
/// page shell stay stock. Only the card list of the sections named in `lsSectionSlugs` is replaced
/// with one row per post: permissions, the Markdown source's size, the date, and the title.
struct TerminalSectionListingRenderer: Renderer {
   /// Slugs of the sections rendered as an `ls -la` listing.
   let lsSectionSlugs: Set<String>

   func render(context: BuildContext) throws -> [OutputFile] {
      let renderer = OutputFileRenderer(context: context)
      return try context.sections
         .filter { !$0.pages.isEmpty }
         .map { section in
            let file = renderer.renderSectionListing(section: section)
            guard self.lsSectionSlugs.contains(section.config.slug) else { return file }
            let html = try Self.replacingCardList(
               in: file.content,
               with: try Self.lsListing(for: section, context: context),
               page: file.outputPath.path
            )
            return OutputFile(outputPath: file.outputPath, content: html)
         }
   }

   /// Swaps SiteKit's `<ul class="sk-post-list">…</ul>` for the terminal listing.
   private static func replacingCardList(in html: String, with listing: String, page: String) throws -> String {
      let listStart = "<ul class=\"sk-post-list\">"
      let listingEnd = "</div></main>"
      guard let start = html.range(of: listStart) else {
         throw TerminalRenderError.markupNotFound(marker: listStart, page: page)
      }
      guard let end = html.range(of: listingEnd, range: start.upperBound..<html.endIndex) else {
         throw TerminalRenderError.markupNotFound(marker: listingEnd, page: page)
      }
      var result = html
      result.replaceSubrange(start.lowerBound..<end.lowerBound, with: listing)
      return result
   }

   private static func lsListing(for section: ContentSection, context: BuildContext) throws -> String {
      let pages = section.pages.sortedByDate()
      let rows = try pages.map { page -> String in
         let url = context.router.pagePath(for: page, in: section.config)
         let size = TerminalFormat.humanSize(bytes: try TerminalFormat.fileSize(of: page.sourcePath))
         let date = TerminalFormat.lsDate(page.date)
         let iso = TerminalFormat.isoDate(page.date)
         var row = "<li class=\"ls-entry\"><a class=\"ls-row\" href=\"\(url)\">"
         row += "<span class=\"ls-perm\" aria-hidden=\"true\">-rw-r--r--</span>"
         row += "<span class=\"ls-size\" aria-label=\"\(size) file\">\(size)</span>"
         row += "<time class=\"ls-date\" datetime=\"\(iso)\">\(date)</time>"
         row += "<span class=\"ls-name\">\(page.title.htmlEscaped)</span></a>"
         if let summary = page.summary, !summary.isEmpty {
            row += "<p class=\"ls-summary\">\(summary.htmlEscaped)</p>"
         }
         row += "</li>"
         return row
      }
      let path = "~/\(section.config.urlPrefix)"
      return "<p class=\"term-line\"><span class=\"term-prompt-sym\">adam@lea ~ %</span> ls -la \(path)</p>"
         + "<p class=\"ls-total\">total \(pages.count)</p>"
         + "<ul class=\"ls-list\">\(rows.joined())</ul>"
   }
}

// MARK: - Post header as `cat post.md`, series-scoped prev/next

/// Renders every section page with a terminal `cat post.md` header and series-aware navigation.
///
/// Pages are rendered by SiteKit's `SectionPageRenderer` (or `renderArticle` directly for series
/// posts), then the stock `<header class="sk-article-header">` is replaced with a prompt line,
/// the title and summary, `stat`-style file info (date, tags, series) and a `wc -w` word count.
///
/// Posts that set `series:` in their front matter get previous/next links scoped to the other
/// posts in that series (oldest first), instead of the section-wide chronological neighbours.
struct TerminalSectionPageRenderer: Renderer {
   private let base = SectionPageRenderer()

   func render(context: BuildContext) throws -> [OutputFile] {
      try self.base.pages(in: context).map { page in
         let section = try Self.section(of: page, in: context)
         let series = Self.seriesPosition(of: page, in: section)
         let html: String
         if let series {
            html = OutputFileRenderer(context: context).renderArticle(
               page: page,
               previousPage: series.previous,
               nextPage: series.next,
               section: section.config
            ).content
         } else {
            html = self.base.renderHTML(page, context: context)
         }
         let outputURL = self.base.outputURL(for: page, context: context)
         let header = Self.catHeader(for: page, section: section.config, series: series, context: context)
         return OutputFile(
            outputPath: outputURL,
            content: try Self.replacingHeader(in: html, with: header, page: outputURL.path)
         )
      }
   }

   private static func section(of page: PageModel, in context: BuildContext) throws -> ContentSection {
      let slug: String? = page.extensionValue("sectionSlug")
      guard let slug, let section = context.sections.first(where: { $0.config.slug == slug }) else {
         throw TerminalRenderError.markupNotFound(marker: "sectionSlug stamp", page: page.sourcePath.path)
      }
      return section
   }

   /// A post's place within its series.
   struct SeriesPosition {
      let name: String
      let index: Int
      let count: Int
      let previous: PageModel?
      let next: PageModel?
   }

   /// Finds the series a page belongs to (front matter `series:`), ordered oldest first.
   private static func seriesPosition(of page: PageModel, in section: ContentSection) -> SeriesPosition? {
      let name: String? = page.extensionValue("series")
      guard let name, !name.isEmpty else { return nil }
      let members = section.pages
         .filter { $0.extensionValue("series") as String? == name }
         .sortedByDate()
         .reversed()
      let ordered = Array(members)
      guard let index = ordered.firstIndex(where: { $0.slug == page.slug }) else { return nil }
      return SeriesPosition(
         name: name,
         index: index,
         count: ordered.count,
         previous: index > 0 ? ordered[index - 1] : nil,
         next: index < ordered.count - 1 ? ordered[index + 1] : nil
      )
   }

   private static func replacingHeader(in html: String, with header: String, page: String) throws -> String {
      let headerStart = "<header class=\"sk-article-header\">"
      let headerEnd = "</header>"
      guard let start = html.range(of: headerStart) else {
         throw TerminalRenderError.markupNotFound(marker: headerStart, page: page)
      }
      guard let end = html.range(of: headerEnd, range: start.upperBound..<html.endIndex) else {
         throw TerminalRenderError.markupNotFound(marker: headerEnd, page: page)
      }
      var result = html
      result.replaceSubrange(start.lowerBound..<end.upperBound, with: header)
      return result
   }

   private static func catHeader(
      for page: PageModel,
      section: SectionConfig,
      series: SeriesPosition?,
      context: BuildContext
   ) -> String {
      let directory = "~/\(section.urlPrefix)"
      let fileName = "\(page.slug).md"
      let prompt = "<span class=\"term-prompt-sym\">adam@lea \(directory) %</span>"

      var info: [String] = [
         "<div><dt>date</dt><dd><time datetime=\"\(TerminalFormat.isoDate(page.date))\">\(TerminalFormat.isoDate(page.date))</time></dd></div>",
      ]
      if !page.tags.isEmpty {
         let tags = page.tags.map { tag in
            "<a class=\"sk-tag-link\" href=\"\(context.router.tagPath(for: tag))\">\(tag.htmlEscaped)</a>"
         }.joined(separator: " ")
         info.append("<div><dt>tags</dt><dd>\(tags)</dd></div>")
      }
      if let series {
         info.append("<div><dt>series</dt><dd>\(series.name.htmlEscaped) <span class=\"term-dim\">[\(series.index + 1)/\(series.count)]</span></dd></div>")
      }

      var parts: [String] = [
         "<p class=\"term-line\">\(prompt) cat \(fileName.htmlEscaped)</p>",
         "<h1 class=\"sk-article-title\">\(page.title.htmlEscaped)</h1>",
      ]
      if let summary = page.summary, !summary.isEmpty {
         parts.append("<p class=\"sk-article-summary\">\(summary.htmlEscaped)</p>")
      }
      parts.append("<dl class=\"term-fileinfo\">\(info.joined())</dl>")
      parts.append("<p class=\"term-line term-wc\">\(prompt) wc -w \(fileName.htmlEscaped)</p>")
      parts.append("<p class=\"term-out\">\(TerminalFormat.wordCount(html: page.htmlContent)) \(fileName.htmlEscaped) <span class=\"term-dim\"># ~\(page.readTimeMinutes) min read</span></p>")

      let classes = series == nil ? "sk-article-header term-cat" : "sk-article-header term-cat term-series"
      return "<header class=\"\(classes)\">\(parts.joined())</header>"
   }
}

// MARK: - Formatting helpers

/// Shell-style formatting shared by the terminal renderers.
enum TerminalFormat {
   /// The size in bytes of the file at `url`.
   ///
   /// - Throws: `TerminalRenderError.fileSizeUnavailable` if the size attribute is missing, or the
   ///   underlying `FileManager` error if the file can't be read.
   static func fileSize(of url: URL) throws -> Int {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      guard let size = attributes[.size] as? Int else {
         throw TerminalRenderError.fileSizeUnavailable(path: url.path)
      }
      return size
   }

   /// Formats a byte count the way `ls -lh` does: `842B`, `4.2K`, `12K`, `1.1M`.
   static func humanSize(bytes: Int) -> String {
      let units = ["B", "K", "M", "G"]
      var value = Double(bytes)
      var unit = 0
      while value >= 1024, unit < units.count - 1 {
         value /= 1024
         unit += 1
      }
      if unit == 0 { return "\(bytes)B" }
      return value < 10
         ? String(format: "%.1f%@", value, units[unit])
         : "\(Int(value.rounded()))\(units[unit])"
   }

   /// `ls`-style date, e.g. `Jan 01 2026`.
   static func lsDate(_ date: Date?) -> String {
      guard let date else { return "" }
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(identifier: "UTC")
      formatter.dateFormat = "MMM dd yyyy"
      return formatter.string(from: date)
   }

   /// ISO `YYYY-MM-DD` date, matching SiteKit's `datetime` attributes.
   static func isoDate(_ date: Date?) -> String {
      guard let date else { return "" }
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withFullDate]
      return formatter.string(from: date)
   }

   /// Number of words in rendered HTML, with tags stripped – what `wc -w` would report on the prose.
   static func wordCount(html: String) -> Int {
      html.replacing(/<[^>]+>/, with: " ")
         .split(whereSeparator: { $0.isWhitespace })
         .count
   }
}
