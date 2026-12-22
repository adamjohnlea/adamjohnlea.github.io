import SiteKit

@main
struct Site {
   static func main() throws {
      try SiteBuilder.blog(configPath: "SiteConfig.yaml")
         // Terminal theme: `cat post.md` headers and series-scoped prev/next on every post.
         .replacing(SectionPageRenderer.self, with: TerminalSectionPageRenderer())
         // Terminal theme: the blog listing renders as `ls -la ~/blog`.
         .replacing(SectionListingRenderer.self, with: TerminalSectionListingRenderer(lsSectionSlugs: ["blog"]))
         .run()
   }
}
