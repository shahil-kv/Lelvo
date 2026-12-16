#!/usr/bin/env python3
"""Builds the website's text pages from the repository's Markdown, so each exists in one place only:

    PRIVACY.md         → website/privacy.html    (the App Store privacy policy URL)
    TERMS.md           → website/terms.html      (terms of use)
    docs/CHANGELOG.md  → website/changelog.html
    docs/ABOUT.md      → website/about.html

Run from the repository root after editing any of them:  python3 Scripts/website-pages.py
Handles the Markdown these files use: headings, paragraphs, bullet lists, bold, inline code and links.
"""
import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "https://github.com/shahil-kv/Lelvo/blob/main/"

# Pages the apps open (Settings → Privacy policy) are built bare: no site menu, footer links or "Support" page. Store
# payment rules (Google Play Payments policy, Apple 3.1.1) treat a donation page reachable from inside the app as an
# in-app payment, so nothing on these pages may lead there.
BARE = {"privacy", "terms"}
WORDMARK_LINK = '<a class="wordmark" href="./" aria-label="Lelvo home">'

# (source, path, search title, description). The search title is the <title>: 30-60 characters with what the page is
# about, since the Markdown heading alone ("Changelog") is too short for search results.
PAGES = [
    ("PRIVACY.md", "privacy", "Lelvo privacy policy: no servers, your photos stay yours",
     "Lelvo's privacy policy: Lelvo has no servers and never receives your data. Your photos go encrypted from your device to your own storage provider."),
    ("TERMS.md", "terms", "Lelvo terms of use: open-source software, your own storage",
     "Lelvo's terms of use: open-source photo backup provided as is, third-party storage responsibility, encryption keys and limitation of liability."),
    ("docs/CHANGELOG.md", "changelog", "Lelvo changelog: what's new for iPhone, Mac and Android",
     "What's new in each version of Lelvo for iPhone, Mac and Android: new features and fixes in the free photo backup to your own storage provider."),
    ("docs/ABOUT.md", "about", "About Lelvo: encrypted photo backup to your own provider",
     "Lelvo is a free, open source photo backup for iPhone, Mac and Android, made by Shahil. Your originals go encrypted to your own Google Drive or Telegram."),
]


def inline(text: str, base: str) -> str:
    text = html.escape(text, quote=False)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)

    def link(m: re.Match) -> str:
        label, href = m.group(1), m.group(2)
        if not re.match(r"^(https?:|mailto:|#)", href):
            href = REPO + str(Path(base) / href)  # a file in the repository, relative to the Markdown file
        return f'<a href="{html.escape(href)}">{label}</a>'

    return re.sub(r"\[([^\]]+)\]\(([^)]+)\)", link, text)


def convert(md: str, base: str) -> tuple[str, str]:
    title, out, para, items = "", [], [], []

    def flush():
        if para:
            out.append(f"<p>{inline(' '.join(para), base)}</p>")
            para.clear()
        if items:
            out.append("<ul>" + "".join(f"<li>{inline(i, base)}</li>" for i in items) + "</ul>")
            items.clear()

    for line in md.splitlines():
        s = line.strip()
        if s.startswith("# "):
            flush(); title = s[2:]
        elif s.startswith("### "):
            flush(); out.append(f"<h3>{inline(s[4:], base)}</h3>")
        elif s.startswith("## "):
            flush(); out.append(f"<h2>{inline(s[3:], base)}</h2>")
        elif s.startswith("- "):
            if para: flush()
            items.append(s[2:])
        elif not s:
            flush()
        elif items and line.startswith("  "):
            items[-1] += " " + s  # continuation of a bullet
        else:
            if items: flush()
            para.append(s)
    flush()
    return title, "\n        ".join(out)


def main() -> None:
    template = (ROOT / "Scripts" / "page.template.html").read_text()
    for source, path, search_title, description in PAGES:
        title, body = convert((ROOT / source).read_text(), str(Path(source).parent))
        page = (template.replace("{{SEARCH_TITLE}}", html.escape(search_title)).replace("{{TITLE}}", html.escape(title)).replace("{{DESCRIPTION}}", html.escape(description))
                .replace("{{PATH}}", path).replace("{{SOURCE}}", source).replace("{{BODY}}", body))
        if path in BARE:
            page = re.sub(r"[ \t]*<!-- site -->.*?<!-- /site -->\n?", "", page, flags=re.S)
            page = re.sub(re.escape(WORDMARK_LINK) + r"(.*?)</a>", r'<span class="wordmark">\1</span>', page, flags=re.S)
            assert 'href="support"' not in page and 'href="./' not in page, f"{path}: a site link survived"
        page = page.replace("<!-- site -->", "").replace("<!-- /site -->", "")
        (ROOT / "website" / f"{path}.html").write_text(page)
        print(f"website/{path}.html updated from {source}")


if __name__ == "__main__":
    main()
