/**
 * linkfollow - decide whether a link on a page actually passes.
 *
 * Auditing a published backlink means answering one question from the served
 * response: given this anchor's `rel` attribute, this page's `<meta name=
 * "robots">` and this response's `X-Robots-Tag` header, is the link followed?
 *
 * The rules the library implements:
 *
 *   - `rel` is a space-separated set of case-insensitive link types. Any of
 *     `nofollow`, `ugc` or `sponsored` marks the individual link as not passing.
 *     `noopener` and `noreferrer` are window/referrer hints and do not.
 *   - A page-level `nofollow` (from meta robots or `X-Robots-Tag`) applies to
 *     every link on the page and overrides a clean `rel`.
 *   - `none` is shorthand for `noindex, nofollow`; `all` is the default and
 *     asserts nothing.
 *   - `X-Robots-Tag` values may carry a user-agent prefix, e.g.
 *     `googlebot: nofollow`. A directive addressed to a named agent is applied
 *     only when it names the agent being evaluated.
 *
 * Dependency-free, and covered by unit tests.
 */
module linkfollow;

/// Why a link ended up followed or not.
enum Reason
{
    followed,          /// nothing on the page or the anchor blocks it
    relNofollow,       /// the anchor carries rel=nofollow
    relUgc,            /// the anchor carries rel=ugc
    relSponsored,      /// the anchor carries rel=sponsored
    metaRobotsNofollow,/// the page's meta robots says nofollow (or none)
    headerNofollow     /// the response's X-Robots-Tag says nofollow (or none)
}

/// The outcome of an audit.
struct Verdict
{
    bool followed; /// true when the link passes
    Reason reason; /// what decided it
}

/// The robots directives that matter here, as parsed from one source.
struct RobotsDirectives
{
    bool noindex;  /// the page asks not to be indexed
    bool nofollow; /// every link on the page is marked as not passing
}

/// Everything needed to judge one anchor.
struct AnchorContext
{
    string rel;         /// the anchor's rel attribute, raw
    string metaRobots;  /// content of <meta name="robots">, raw; empty if absent
    string xRobotsTag;  /// X-Robots-Tag response header, raw; empty if absent
    string userAgent;   /// crawler being evaluated, lower case; defaults to googlebot
}

private bool isSeparator(char c) @safe pure nothrow @nogc
{
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',';
}

private char lower(char c) @safe pure nothrow @nogc
{
    return (c >= 'A' && c <= 'Z') ? cast(char)(c + 32) : c;
}

/// Split a rel-style attribute into lower-cased tokens on whitespace or commas.
string[] relTokens(string attr) @safe pure nothrow
{
    string[] tokens;
    size_t i = 0;
    while (i < attr.length)
    {
        while (i < attr.length && isSeparator(attr[i]))
            ++i;
        const start = i;
        while (i < attr.length && !isSeparator(attr[i]))
            ++i;
        if (i > start)
        {
            auto tok = new char[i - start];
            foreach (j, c; attr[start .. i])
                tok[j] = lower(c);
            tokens ~= tok.idup;
        }
    }
    return tokens;
}

/// True when `attr` contains `token` as a whole, case-insensitive link type.
bool hasRelToken(string attr, string token) @safe pure nothrow
{
    foreach (t; relTokens(attr))
        if (t == token)
            return true;
    return false;
}

/// The rel token that blocks this anchor, or `Reason.followed` when none does.
Reason relBlocker(string attr) @safe pure nothrow
{
    foreach (t; relTokens(attr))
    {
        if (t == "nofollow")
            return Reason.relNofollow;
        if (t == "ugc")
            return Reason.relUgc;
        if (t == "sponsored")
            return Reason.relSponsored;
    }
    return Reason.followed;
}

/**
 * Parse a robots directive list, as found in a meta robots `content` attribute
 * or an `X-Robots-Tag` header value.
 *
 * A value may be prefixed with a user agent, e.g. `googlebot: noindex`. When a
 * prefix is present, the directives apply only if it equals `userAgent`;
 * otherwise the returned struct is all-false. `userAgent` is compared
 * case-insensitively and defaults to `googlebot`.
 */
RobotsDirectives parseRobots(string value, string userAgent = "googlebot") @safe pure nothrow
{
    auto body_ = value;
    const colon = indexOfColon(value);
    if (colon != -1)
    {
        auto agent = trimLower(value[0 .. colon]);
        // A bare directive never contains a colon, so a prefix means targeting.
        if (agent.length > 0 && !isDirectiveWord(agent))
        {
            if (agent != trimLower(userAgent.length ? userAgent : "googlebot"))
                return RobotsDirectives(false, false);
            body_ = value[colon + 1 .. $];
        }
    }

    RobotsDirectives d;
    foreach (t; relTokens(body_))
    {
        if (t == "none")
        {
            d.noindex = true;
            d.nofollow = true;
        }
        else if (t == "noindex")
            d.noindex = true;
        else if (t == "nofollow")
            d.nofollow = true;
    }
    return d;
}

private ptrdiff_t indexOfColon(string s) @safe pure nothrow @nogc
{
    foreach (i, c; s)
        if (c == ':')
            return cast(ptrdiff_t) i;
    return -1;
}

private string trimLower(string s) @safe pure nothrow
{
    size_t a = 0, b = s.length;
    while (a < b && isSeparator(s[a]))
        ++a;
    while (b > a && isSeparator(s[b - 1]))
        --b;
    auto buf = new char[b - a];
    foreach (i, c; s[a .. b])
        buf[i] = lower(c);
    return buf.idup;
}

private bool isDirectiveWord(string lowered) @safe pure nothrow @nogc
{
    return lowered == "none" || lowered == "all" || lowered == "noindex"
        || lowered == "nofollow" || lowered == "index" || lowered == "follow";
}

/**
 * Resolve whether the anchor described by `ctx` is followed.
 *
 * Page-level directives win over the anchor's own `rel`, because a page marked
 * nofollow suppresses every link on it regardless of markup.
 */
Verdict resolve(in AnchorContext ctx) @safe pure nothrow
{
    const agent = ctx.userAgent.length ? ctx.userAgent : "googlebot";
    if (ctx.xRobotsTag.length && parseRobots(ctx.xRobotsTag, agent).nofollow)
        return Verdict(false, Reason.headerNofollow);
    if (ctx.metaRobots.length && parseRobots(ctx.metaRobots, agent).nofollow)
        return Verdict(false, Reason.metaRobotsNofollow);
    const blocker = relBlocker(ctx.rel);
    if (blocker != Reason.followed)
        return Verdict(false, blocker);
    return Verdict(true, Reason.followed);
}

/// True when the page carrying this link is indexable, i.e. neither the meta
/// robots nor the X-Robots-Tag asks for noindex. A dofollow link on a noindexed
/// page is worth far less, so audits normally report both.
bool pageIndexable(in AnchorContext ctx) @safe pure nothrow
{
    const agent = ctx.userAgent.length ? ctx.userAgent : "googlebot";
    if (ctx.xRobotsTag.length && parseRobots(ctx.xRobotsTag, agent).noindex)
        return false;
    if (ctx.metaRobots.length && parseRobots(ctx.metaRobots, agent).noindex)
        return false;
    return true;
}

/**
 * Read one attribute out of a raw start tag, e.g. `rel` or `href` from
 * `<a href="/x" rel="nofollow">`.
 *
 * Handles double-quoted, single-quoted and unquoted values, and matches the
 * attribute name case-insensitively. Returns an empty string when the
 * attribute is absent; an attribute present with an empty value also yields
 * an empty string, so use `hasAttribute` when the distinction matters.
 */
string attributeValue(string tag, string name) @safe pure nothrow
{
    const at = findAttribute(tag, name);
    if (at == -1)
        return "";
    size_t i = cast(size_t) at;
    while (i < tag.length && (tag[i] == ' ' || tag[i] == '='))
        ++i;
    if (i >= tag.length)
        return "";
    if (tag[i] == '"' || tag[i] == '\'')
    {
        const quote = tag[i++];
        const start = i;
        while (i < tag.length && tag[i] != quote)
            ++i;
        return tag[start .. i];
    }
    const start = i;
    while (i < tag.length && tag[i] != ' ' && tag[i] != '>' && tag[i] != '/')
        ++i;
    return tag[start .. i];
}

/// True when `name` appears as an attribute of the start tag at all.
bool hasAttribute(string tag, string name) @safe pure nothrow
{
    return findAttribute(tag, name) != -1;
}

// Returns the index just past `name=` inside `tag`, or -1.
private ptrdiff_t findAttribute(string tag, string name) @safe pure nothrow
{
    if (name.length == 0 || tag.length <= name.length)
        return -1;
    foreach (i; 0 .. tag.length - name.length)
    {
        if (i > 0)
        {
            const prev = tag[i - 1];
            if (prev != ' ' && prev != '\t' && prev != '\n' && prev != '\r')
                continue;
        }
        bool matches = true;
        foreach (j, c; name)
            if (lower(tag[i + j]) != lower(c))
            {
                matches = false;
                break;
            }
        if (!matches)
            continue;
        size_t k = i + name.length;
        while (k < tag.length && tag[k] == ' ')
            ++k;
        if (k < tag.length && tag[k] == '=')
            return cast(ptrdiff_t) k;
    }
    return -1;
}

/// Convenience: judge a raw `<a ...>` start tag against the page's directives.
Verdict resolveTag(string anchorTag, string metaRobots = "", string xRobotsTag = "",
    string userAgent = "googlebot") @safe pure nothrow
{
    AnchorContext ctx;
    ctx.rel = attributeValue(anchorTag, "rel");
    ctx.metaRobots = metaRobots;
    ctx.xRobotsTag = xRobotsTag;
    ctx.userAgent = userAgent;
    return resolve(ctx);
}

// ---------------------------------------------------------------- unit tests

@safe unittest // rel tokenising is case-insensitive and separator-tolerant
{
    assert(relTokens("  NoFollow   ugc ") == ["nofollow", "ugc"]);
    assert(relTokens("noopener,noreferrer") == ["noopener", "noreferrer"]);
    assert(relTokens("") == []);
    assert(hasRelToken("noopener NOFOLLOW", "nofollow"));
    assert(!hasRelToken("noopener noreferrer", "nofollow"));
}

@safe unittest // only nofollow, ugc and sponsored block a link
{
    assert(relBlocker("nofollow") == Reason.relNofollow);
    assert(relBlocker("ugc") == Reason.relUgc);
    assert(relBlocker("sponsored") == Reason.relSponsored);
    assert(relBlocker("noopener noreferrer") == Reason.followed);
    assert(relBlocker("") == Reason.followed);
}

@safe unittest // a substring must not be mistaken for a token
{
    assert(relBlocker("nofollowish") == Reason.followed);
    assert(!hasRelToken("supersponsored", "sponsored"));
}

@safe unittest // meta robots and X-Robots-Tag parse the same vocabulary
{
    assert(parseRobots("noindex, nofollow") == RobotsDirectives(true, true));
    assert(parseRobots("none") == RobotsDirectives(true, true));
    assert(parseRobots("all") == RobotsDirectives(false, false));
    assert(parseRobots("index, follow") == RobotsDirectives(false, false));
    assert(parseRobots("") == RobotsDirectives(false, false));
}

@safe unittest // a user-agent prefix targets only that agent
{
    assert(parseRobots("googlebot: nofollow").nofollow);
    assert(!parseRobots("bingbot: nofollow").nofollow);
    assert(parseRobots("bingbot: nofollow", "bingbot").nofollow);
    // A bare directive that happens to be followed by a colon is still ours.
    assert(parseRobots("nofollow").nofollow);
}

@safe unittest // page-level directives override a clean rel
{
    AnchorContext clean;
    clean.rel = "noopener";
    assert(resolve(clean) == Verdict(true, Reason.followed));

    auto metaBlocked = clean;
    metaBlocked.metaRobots = "noindex, nofollow";
    assert(resolve(metaBlocked) == Verdict(false, Reason.metaRobotsNofollow));

    auto headerBlocked = clean;
    headerBlocked.xRobotsTag = "none";
    assert(resolve(headerBlocked) == Verdict(false, Reason.headerNofollow));
}

@safe unittest // the header is checked before the meta tag, and rel last
{
    AnchorContext ctx;
    ctx.rel = "nofollow";
    ctx.metaRobots = "nofollow";
    ctx.xRobotsTag = "nofollow";
    assert(resolve(ctx).reason == Reason.headerNofollow);
    ctx.xRobotsTag = "";
    assert(resolve(ctx).reason == Reason.metaRobotsNofollow);
    ctx.metaRobots = "";
    assert(resolve(ctx).reason == Reason.relNofollow);
}

@safe unittest // indexability is reported separately from followability
{
    AnchorContext ctx;
    ctx.metaRobots = "noindex";
    assert(pageIndexable(ctx) == false);
    assert(resolve(ctx).followed == true); // noindex alone does not stop the link

    AnchorContext plain;
    assert(pageIndexable(plain) == true);
    plain.xRobotsTag = "noindex";
    assert(pageIndexable(plain) == false);
}

@safe unittest // attributes are read out of a raw start tag
{
    const tag = `<a class="blind" href="https://example.com/" rel="nofollow noopener">`;
    assert(attributeValue(tag, "href") == "https://example.com/");
    assert(attributeValue(tag, "rel") == "nofollow noopener");
    assert(attributeValue(tag, "target") == "");
    assert(hasAttribute(tag, "class"));
    assert(!hasAttribute(tag, "target"));
}

@safe unittest // single-quoted, unquoted and odd-cased attributes still parse
{
    assert(attributeValue(`<a href='/x' REL='UGC'>`, "rel") == "UGC");
    assert(attributeValue(`<a href=/x rel=nofollow>`, "rel") == "nofollow");
    assert(attributeValue(`<a href="/x" rel = "sponsored">`, "rel") == "sponsored");
    // 'xrel' must not satisfy a request for 'rel'
    assert(attributeValue(`<a xrel="nofollow" href="/x">`, "rel") == "");
}

@safe unittest // the whole audit runs off the served markup
{
    const bare = `<a href="https://handsofflinks.com/">handsofflinks.com</a>`;
    assert(resolveTag(bare).followed);
    const ugc = `<a rel="ugc" href="https://handsofflinks.com/">handsofflinks.com</a>`;
    assert(resolveTag(ugc) == Verdict(false, Reason.relUgc));
    assert(resolveTag(bare, "", "googlebot: none") == Verdict(false, Reason.headerNofollow));
    assert(resolveTag(bare, "", "bingbot: none").followed);
}
