/// Shown in the About window. The same notices are in ThirdPartyNotices.md, and a test keeps the two together.
public enum Acknowledgements {
    public static let text = [
        notice("CodexBar", "github.com/steipete/CodexBar", say("Acknowledgements.theMenuBarPanel"), "Copyright (c) 2026 Peter Steinberger"),
        notice("LiteLLM", "github.com/BerriAI/litellm", say("Acknowledgements.theAutomaticPriceCheck"), "Copyright (c) 2023 Berri AI"),
        notice("models.dev", "github.com/anomalyco/models.dev", say("Acknowledgements.theAutomaticPriceCheck2"), "Copyright (c) 2025 models.dev"),
        notice("T3 Code", "github.com/pingdotgg/t3code", say("Acknowledgements.theUsageReaders"), "Copyright (c) 2026 T3 Tools Inc."),
        sparkle,
    ].joined(separator: "\n\n\n")

    private static func notice(_ name: String, _ page: String, _ use: String, _ copyright: String) -> String { "\(name)\n\(use)\n\(page)\n\nMIT License\n\n\(copyright)\n\n\(mit)" }
    private static let mit = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
