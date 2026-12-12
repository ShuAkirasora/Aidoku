//
//  NovelStyles.swift
//  Aidoku
//
//  LOCAL PATCH: kindle — stylesheet for reflowable novels.
//
//  The body sets no font family, size or line height and nothing uses !important, so the
//  reader's own Kindle font, size, spacing and margin settings stay in control. Sizes are in em.
//

enum NovelFullPageImageStyle: String, Sendable, Hashable {
    /// `max-width/max-height: 100%`
    case percent
    /// `height: 95vh` (fills the page height when the converter supports viewport units)
    case viewport
}

enum NovelStyles {
    static func css(writingMode: NovelWritingMode, fullPageImageStyle: NovelFullPageImageStyle) -> String {
        var css = """
        @charset "UTF-8";
        html, body { margin: 0; padding: 0; }
        p { margin: 0; text-indent: 2em; text-align: justify; }
        body.spaced p { text-indent: 0; margin: 0 0 0.6em 0; }
        p.scene { text-indent: 0; text-align: center; margin: 1em 0; }
        p.missing { text-indent: 0; text-align: center; margin: 0.5em 0; }
        p.caption { text-indent: 0; text-align: center; font-size: 0.85em; margin: 0.3em 0 0 0; }
        p.meta { text-indent: 0; margin: 0 0 0.4em 0; }
        p.desc { text-indent: 2em; margin: 0 0 0.4em 0; }
        h1, h2, h3, h4, h5, h6 { text-indent: 0; font-weight: bold; }
        h1.vol { text-align: center; font-size: 1.6em; margin: 3em 0 1em 0; }
        h1.book { text-align: center; font-size: 1.5em; margin: 2em 0 1em 0; }
        h2.chap { text-align: center; font-size: 1.3em; margin: 1em 0 1.5em 0; }
        h3.sec { text-align: center; font-size: 1.15em; margin: 1em 0 1em 0; }
        h4 { font-size: 1.1em; margin: 0.8em 0 0.5em 0; }
        h5, h6 { font-size: 1em; margin: 0.8em 0 0.5em 0; }
        div.illus-inline { text-indent: 0; text-align: center; margin: 0.6em 0; }
        div.illus-inline img { max-width: 100%; }
        img.inline { max-height: 1.2em; vertical-align: middle; }
        div.illus-full { text-indent: 0; text-align: center; margin: 0; padding: 0; page-break-before: always; page-break-after: always; }
        div.cover { text-indent: 0; text-align: center; margin: 0; padding: 0; }
        div.cover img { max-width: 100%; max-height: 100%; }
        blockquote { margin: 0.6em 1.5em; }
        blockquote p { text-indent: 0; }
        ul, ol { margin: 0.5em 0 0.5em 1.5em; padding: 0; }
        li { margin: 0.2em 0; }
        table { border-collapse: collapse; margin: 0.6em auto; }
        th, td { border: 1px solid #888888; padding: 0.2em 0.4em; text-indent: 0; }
        pre { white-space: pre-wrap; font-size: 0.85em; margin: 0.6em 0; }
        ol.toc { list-style-type: none; margin: 0; padding: 0; }
        ol.toc li { margin: 0.35em 0; }
        ol.toc li.vol { font-weight: bold; margin-top: 0.8em; }
        ruby rt { font-size: 0.5em; }

        """
        switch fullPageImageStyle {
            case .percent:
                css += "div.illus-full img { max-width: 100%; max-height: 100%; }\n"
            case .viewport:
                css += "div.illus-full img { height: 95vh; width: auto; max-width: 100%; }\n"
        }
        if writingMode == .vertical {
            css += """
            html.vrtl { writing-mode: vertical-rl; -webkit-writing-mode: vertical-rl; -epub-writing-mode: vertical-rl; }
            html.vrtl p { text-align: justify; }
            html.vrtl body.spaced p { margin: 0 0.6em 0 0; }
            html.vrtl h2.chap { margin: 0 1.5em 0 1em; }
            html.vrtl h3.sec { margin: 0 1em; }
            html.vrtl div.illus-inline img { max-height: 100%; max-width: none; }
            span.tcy { text-combine-upright: all; -webkit-text-combine: horizontal; -epub-text-combine: horizontal; }

            """
        }
        return css
    }
}
