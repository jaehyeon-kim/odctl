"""Ranks the pages of the site's search, and adds words that readers type.

The search counts how often a word stands in a section, so an old changelog entry or a
page on one detail can come before the page that explains the subject. `RANK` sets the
weight of such pages. `WORDS` gives a page words that a reader types and the page seldom uses. The
results show them as labels under the page's title. A page with a word comes first in
every search that has it, so a word must be right for that page on its own: "mining",
not "process mining", which would put the page first for "process" too.
"""

from mkdocs.exceptions import PluginError

# The start of a page's path, and its weight. A page that is not listed has 1.
RANK = {
    "about/changelog.md": 0.2,
    "ai/": 0.5,
    "guides/desflow.md": 0.7,
    "guides/feast-vector-retrieval.md": 0.7,
    "guides/mlflow-gateway.md": 0.7,
    "guides/openmetadata-connectors.md": 0.7,
    "profiles/": 1.5,
}

WORDS = {
    "getting-started.md": ["install"],
    "guides/valkey.md": ["Redis"],
}


def on_nav(nav, config, files):
    """Stops the build when a page or folder named above does not exist.

    Args:
        nav: The site's navigation.
        config: The MkDocs config.
        files: The files of the site.

    Returns:
        The navigation, unchanged.

    Raises:
        PluginError: If an entry of `RANK` or `WORDS` matches no page.
    """
    paths = [file.src_uri for file in files.documentation_pages()]
    for name in [*RANK, *WORDS]:
        if not any(path.startswith(name) for path in paths):
            raise PluginError(f"scripts/search_ranking.py names no page: {name}")
    return nav


def on_page_markdown(markdown, page, config, files):
    """Gives a page its weight and its words, which the search plugin reads.

    Args:
        markdown: The page's text.
        page: The page.
        config: The MkDocs config.
        files: The files of the site.

    Returns:
        The text, unchanged.
    """
    path = page.file.src_uri
    for start, weight in RANK.items():
        if path.startswith(start):
            page.meta["search"] = {"boost": weight, **(page.meta.get("search") or {})}
    if path in WORDS:
        page.meta["tags"] = WORDS[path]
    return markdown
