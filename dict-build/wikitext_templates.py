"""MediaWiki's template language, as far as the reference templates of the German Wiktionary use it.

wikitext_references.py renders a reference with the page's own templates, read from the same dump, so that a
parameter is what the template calls it, in its case, and a field the template does not show is not shown. This
module expands a piece of wikitext the way MediaWiki's preprocessor does: braces matched from the inside out, a
template's parameters, and the parser functions these templates call. What it does not know (a Lua module, a function,
a missing template) raises Unknown: the caller leaves the reference out and counts it.

Standard library only. The expansion is wikitext still: links and markup are left for the caller to read.
"""
import math
import re
import urllib.parse


class Unknown(Exception):
    """A template, a module or a function this reading does not know."""


_COMMENT = re.compile(r'<!--.*?(?:-->|\Z)', re.S)
_LITERAL = re.compile(r'<nowiki\s*/>|<(nowiki|pre|math)\b[^>]*>(.*?)</\1\s*>', re.S | re.I)
_PLACEHOLDER = re.compile('\x7f(\\d+)\x7f')
_SPECIAL = re.compile(r'[{}\[\]|=]')
_REDIRECT = re.compile(r'\s*#(?:REDIRECT|WEITERLEITUNG)\s*:?\s*\[\[\s*(?:Vorlage|Template)\s*:\s*([^\]|#]+)', re.I)
_SUBST = re.compile(r'\s*(?:safesubst|subst)\s*:', re.I)
_ERROR = re.compile(r'<(?:strong|span|p|div)\s[^>]*\bclass="[^"]*\berror\b')
_NUMERIC = re.compile(r'[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?')
ERROR = '<strong class="error">%s</strong>'
DEPTH = 40   # templates inside templates; deeper is a loop


class Part:
    """One part of {{a|b|c=d}}: its pieces, and for c=d the pieces before the first "=" as the name."""
    __slots__ = ('name', 'value')

    def __init__(self):
        self.name, self.value = None, []

    def full(self):
        return self.value if self.name is None else self.name + ['='] + self.value


def parse(text):
    """Wikitext as a list of pieces: text, ('tpl', parts) for {{…}} and ('arg', parts) for {{{…}}}. As in MediaWiki,
    a closing run of braces takes three of the opening ones if both have three, else two; a "|" inside [[…]] splits
    nothing; what is never closed stays text."""
    root, stack = [], []   # stack: [opening character, how many of it are unmatched, parts]

    def add(piece, to=None):
        out = to if to is not None else (stack[-1][2][-1].value if stack else root)
        if isinstance(piece, str) and out and isinstance(out[-1], str):
            out[-1] += piece
        elif piece != '':
            out.append(piece)

    def literal(top, count, close=''):
        pieces = [top[0] * count]
        for n, part in enumerate(top[2]):
            pieces.extend((['|'] if n else []) + part.full())
        return pieces + [close]

    i, n = 0, len(text)
    while i < n:
        m = _SPECIAL.search(text, i)
        if not m:
            add(text[i:])
            break
        add(text[i:m.start()])
        i, ch = m.start(), m.group()
        top = stack[-1] if stack else None
        if ch in '{[':
            j = i
            while j < n and text[j] == ch:
                j += 1
            if j - i >= 2:
                stack.append([ch, j - i, [Part()]])
            else:
                add(ch)
            i = j
        elif top and ch == {'{': '}', '[': ']'}[top[0]]:
            j = i
            while j < n and text[j] == ch and j - i < top[1]:
                j += 1
            match = min(j - i, 3 if ch == '}' else 2)
            if match < 2:
                add(text[i:j])
                i = j
                continue
            stack.pop()
            i += match
            left = top[1] - match
            if left >= 2:    # "{{{{{1}}}|x}}": the two braces left over open a template around the parameter
                stack.append([top[0], left, [Part()]])
            elif left:
                add(top[0])
            if ch == ']':
                for piece in literal(top, 2, ']]'):
                    add(piece)
            else:
                add(('arg' if match == 3 else 'tpl', top[2]))
        elif ch == '|' and top and top[0] == '{':
            top[2].append(Part())
            i += 1
        elif ch == '=' and top and top[0] == '{' and len(top[2]) > 1 and top[2][-1].name is None:
            part = top[2][-1]
            part.name, part.value = part.value, []
            i += 1
        else:
            add(ch)
            i += 1
    while stack:
        top = stack.pop()
        for piece in literal(top, top[1]):
            add(piece)
    return root


def transcluded(text):
    """What a page gives when another page uses it as a template."""
    text = _COMMENT.sub('', text)
    if '<onlyinclude>' in text:
        text = ''.join(re.findall(r'<onlyinclude>(.*?)(?:</onlyinclude>|\Z)', text, re.S))
    text = re.sub(r'<noinclude>.*?(?:</noinclude>|\Z)', '', text, flags=re.S)
    return re.sub(r'</?(?:includeonly|noinclude)>', '', text)


def _number(text):
    return float(text) if _NUMERIC.fullmatch(text) else None


def _same(a, b):
    """#ifeq and #switch compare two numbers as numbers: "01" is "1"."""
    x, y = _number(a), _number(b)
    return x == y if x is not None and y is not None else a == b


class _ExprError(Exception):
    pass


def _round(value, digits):
    scale = 10.0 ** digits   # half away from zero, as PHP rounds
    return math.copysign(math.floor(abs(value) * scale + 0.5) / scale, value)


_EXPR_TOKEN = re.compile(r'\s*(?:([0-9.]+)|([A-Za-z]+)|(<=|>=|<>|!=|[-+*/^()=<>]))')
_EXPR_UNARY = {'not': lambda x: float(not x), 'abs': abs, 'trunc': math.trunc, 'floor': math.floor,
               'ceil': math.ceil, 'sqrt': math.sqrt, 'exp': math.exp, 'ln': math.log}
_EXPR_LEVELS = (('or',), ('and',), ('=', '!=', '<>', '<', '>', '<=', '>='), ('round',), ('+', '-'),
                ('*', '/', 'div', 'mod', 'fmod'), ('^',))


def expr(text):
    """#expr: the value of an arithmetic expression. A date such as "2008-07-05" is one too, as {{FormatDate}}
    relies on; a word that is no operator is an error, which {{#iferror:}} then catches."""
    tokens, pos = [], 0
    text = text.strip()
    while pos < len(text):
        m = _EXPR_TOKEN.match(text, pos)
        if not m:
            raise _ExprError(text)
        number, word, sign = m.groups()
        if number is not None:   # as PHP casts it: the digits up to a second point
            digits = re.match(r'\d*\.?\d*', number).group()
            tokens.append(float(digits) if digits.strip('.') else 0.0)
        else:
            tokens.append(word.lower() if word else sign)
        pos = m.end()
    at = 0

    def peek():
        return tokens[at] if at < len(tokens) else None

    def operand():
        nonlocal at
        token = peek()
        at += 1
        if isinstance(token, float):
            return token
        if token == '(':
            value = level(0)
            if peek() != ')':
                raise _ExprError(text)
            at += 1
            return value
        if token in ('-', '+'):
            value = operand()
            return -value if token == '-' else value
        if token in _EXPR_UNARY:
            return float(_EXPR_UNARY[token](operand()))
        if token == 'pi':
            return math.pi
        raise _ExprError(text)

    def level(n):
        nonlocal at
        if n == len(_EXPR_LEVELS):
            return operand()
        value = level(n + 1)
        while isinstance(peek(), str) and peek() in _EXPR_LEVELS[n]:
            op = peek()
            at += 1
            other = level(n + 1)
            if op in ('/', 'div', 'mod', 'fmod') and not other:
                raise _ExprError(text)
            value = {'or': lambda: float(bool(value) or bool(other)), 'and': lambda: float(bool(value) and bool(other)),
                     '=': lambda: float(value == other), '!=': lambda: float(value != other),
                     '<>': lambda: float(value != other), '<': lambda: float(value < other),
                     '>': lambda: float(value > other), '<=': lambda: float(value <= other),
                     '>=': lambda: float(value >= other), 'round': lambda: _round(value, int(other)),
                     '+': lambda: value + other, '-': lambda: value - other, '*': lambda: value * other,
                     '/': lambda: value / other, 'div': lambda: value / other,
                     'mod': lambda: float(math.fmod(int(value), int(other))), 'fmod': lambda: math.fmod(value, other),
                     '^': lambda: value ** other}[op]()
        return value

    if not tokens:
        return ''
    try:
        value = level(0)
    except (ValueError, OverflowError, ZeroDivisionError, IndexError):
        raise _ExprError(text) from None
    if at != len(tokens):
        raise _ExprError(text)
    return str(int(value)) if value == int(value) and abs(value) < 1e15 else '%.14G' % value


def _str(function, args):
    """Module Str of the German Wiktionary: pieces of a string, counted in characters from 1."""
    text = args.get('1', '')

    def number(key):
        value = _number(args.get(key, '').strip())
        return int(value) if value is not None else None

    a, b = number('2'), number('3')
    if function == 'len':
        return str(len(text))
    if function == 'left':
        return text[:a] if a and a >= 1 else ''
    if function == 'right':
        return text[-a:] if a and a >= 1 else ''
    if function == 'index':
        return text[a - 1:a] if a and a >= 1 else ''
    if function == 'sub':
        if a is None or b is None or b < 1:
            return ''
        return text[max(a, 1) - 1:max(a, 1) - 1 + b]
    if function == 'crop':
        return text[:len(text) - a] if a and a >= 1 else text
    if function == 'cropleft':
        return text[a:] if a and a >= 1 else text
    if function == 'find':
        return str(text.find(args['2']) + 1 or -1) if args.get('2') else '1'
    raise Unknown('#invoke:Str|' + function)


def _replacements(module, function):
    """Module ErsetzeZeichen writes a headword the way the address of a reference work has it. Each of its functions
    is a list of replacements, read here from the module's own text: [(old, new)], or None."""
    m = re.search(r'function export\.%s\(word\)(.*?)\n\s*return word' % re.escape(function), module, re.S)
    if not m:
        return None
    pairs = re.findall(r'gsub\(word, "((?:[^"\\]|\\.)*)", "((?:[^"\\]|\\.)*)"\)', m.group(1))
    return [tuple(re.sub(r'%(.)', r'\1', x) for x in pair) for pair in pairs]   # "%." is a plain "." in Lua


class Expander:
    """Expands wikitext with the templates and modules of a wiki: {title with its namespace: wikitext}."""

    def __init__(self, pages):
        self.pages = pages
        self._parsed = {}
        self._literal = []   # what <nowiki> keeps from being read as wikitext

    def expand(self, wikitext, page):
        """The wikitext of a page named `page` with every template expanded."""
        text = _COMMENT.sub('', wikitext)
        text = re.sub(r'<includeonly>.*?(?:</includeonly>|\Z)', '', text, flags=re.S)
        text = re.sub(r'</?(?:noinclude|onlyinclude)>', '', text)
        out = self._eval(parse(self._protect(text)), {}, page, 0)
        # Back as text that no later reading takes for markup.
        return _PLACEHOLDER.sub(lambda m: ''.join('&#%d;' % ord(c) if c in '[]{}|\'<>' else c
                                                  for c in self._literal[int(m.group(1))]), out)

    def _protect(self, text):
        def keep(m):
            self._literal.append(m.group(2) or '')
            return '\x7f%d\x7f' % (len(self._literal) - 1)
        return _LITERAL.sub(keep, text)

    def _template(self, name):
        if name not in self._parsed:
            title = name
            for _ in range(4):
                text = self.pages.get('Vorlage:' + title)
                if text is None:
                    raise Unknown(name)
                m = _REDIRECT.match(text)
                if not m:
                    break
                title = ' '.join(m.group(1).replace('_', ' ').split())
            else:
                raise Unknown(name)
            self._parsed[name] = parse(self._protect(transcluded(text)))
        return self._parsed[name]

    def _eval(self, pieces, args, page, depth):
        out = []
        for piece in pieces:
            if isinstance(piece, str):
                out.append(piece)
            elif piece[0] == 'arg':
                parts = piece[1]
                name = self._eval(parts[0].full(), args, page, depth).strip()
                if name in args:
                    out.append(args[name])
                elif len(parts) > 1:
                    out.append(self._eval(parts[1].full(), args, page, depth))
                else:
                    out.append('{{{%s}}}' % name)
            else:
                out.append(self._call(piece[1], args, page, depth))
        return ''.join(out)

    def _call(self, parts, args, page, depth):
        title = self._eval(parts[0].value, args, page, depth).strip()
        m = _SUBST.match(title)
        if m:
            title = title[m.end():].strip()
        rest = parts[1:]

        def value(n, strip=True):
            if n >= len(rest):
                return ''
            text = self._eval(rest[n].full(), args, page, depth)
            return text.strip() if strip else text

        if not rest and title in ('PAGENAME', 'FULLPAGENAME', 'BASEPAGENAME', 'SUBPAGENAME', 'ROOTPAGENAME'):
            return page
        if not rest and title in ('NAMESPACE', 'TALKSPACE', 'SUBJECTSPACE'):
            return ''   # a reference stands on a page of the dictionary itself
        if not rest and title in ('NAMESPACENUMBER', '!', '='):
            return {'NAMESPACENUMBER': '0', '!': '|', '=': '='}[title]
        name, colon, first = title.partition(':')
        function = name.strip().lower()
        first = first.strip()
        if colon and function == '#if':
            return value(0) if first else value(1)
        if colon and function == '#ifeq':
            return value(1) if _same(first, value(0)) else value(2)
        if colon and function == '#switch':
            return self._switch(first, rest, args, page, depth)
        if colon and function == '#iferror':
            if _ERROR.search(first):
                return value(0)
            return value(1) if len(rest) > 1 else first
        if colon and function in ('#expr', '#ifexpr'):
            try:
                result = expr(first)
            except _ExprError:
                return ERROR % 'Expression error'
            if function == '#expr':
                return result
            return value(0) if result and float(result) else value(1)
        if colon and function == '#invoke':
            return self._invoke(first, value(0), rest[1:], args, page, depth)
        if colon and function == '#tag':
            if first.lower() == 'nowiki':
                self._literal.append(value(0, False))
                return '\x7f%d\x7f' % (len(self._literal) - 1)
            return '' if first.lower() == 'ref' else '<%s>%s</%s>' % (first, value(0, False), first)
        if colon and function == '#isbn':   # the number as a link to the book search
            return 'ISBN ' + first
        if colon and function in ('lc', 'uc', 'lcfirst', 'ucfirst'):
            return {'lc': first.lower(), 'uc': first.upper(), 'lcfirst': first[:1].lower() + first[1:],
                    'ucfirst': first[:1].upper() + first[1:]}[function]
        if colon and function == 'urlencode':
            mode = value(0).upper()
            if mode == 'WIKI':
                return urllib.parse.quote(first.replace(' ', '_'), safe='-_.:/~')
            if mode == 'PATH':
                return urllib.parse.quote(first, safe='-_.')
            return urllib.parse.quote_plus(first).replace('~', '%7E')   # as PHP's urlencode
        if colon and function == 'anchorencode':
            return first.replace(' ', '_')
        if colon and function in ('padleft', 'padright'):
            length, pad = _number(value(0)), value(1, False) if len(rest) > 1 else '0'
            fill = max(int(length or 0) - len(first), 0)
            padding = (pad * fill)[:fill] if pad else ''
            return padding + first if function == 'padleft' else first + padding
        if colon and function == 'ns':
            spaces = {'0': '', '10': 'Vorlage', '14': 'Kategorie', '828': 'Modul'}
            if first not in spaces:
                raise Unknown('ns:' + first)
            return spaces[first]
        if function.startswith('#') or title.startswith(':') or not title:
            raise Unknown(name.strip() or '(empty)')
        template = ' '.join(re.sub(r'^\s*(?:Vorlage|Template)\s*:', '', title, flags=re.I).replace('_', ' ').split())
        body = self._template(template)
        if depth >= DEPTH:
            raise Unknown('(loop) ' + template)
        called, n = {}, 0
        for part in rest:
            if part.name is None:   # a value by its place keeps its spaces, one by its name does not
                n += 1
                called[str(n)] = self._eval(part.value, args, page, depth)
            else:
                called[self._eval(part.name, args, page, depth).strip()] = self._eval(part.value, args, page,
                                                                                      depth).strip()
        return self._eval(body, called, page, depth + 1)

    def _switch(self, wanted, rest, args, page, depth):
        found, default, last = False, None, None
        for part in rest:
            if part.name is not None:
                last = None
                test = self._eval(part.name, args, page, depth).strip()
                if found or _same(test, wanted):
                    return self._eval(part.value, args, page, depth).strip()
                if test == '#default':
                    default = part.value
            else:   # several cases with one result: "a | b = …"
                last = self._eval(part.value, args, page, depth).strip()
                if _same(last, wanted):
                    found = True
        if last is not None:   # a last part without "=" is the default
            return last
        return self._eval(default, args, page, depth).strip() if default is not None else ''

    def _invoke(self, module, function, rest, args, page, depth):
        called, n = {}, 0
        for part in rest:
            if part.name is None:
                n += 1
                called[str(n)] = self._eval(part.value, args, page, depth)
            else:
                called[self._eval(part.name, args, page, depth).strip()] = self._eval(part.value, args, page,
                                                                                      depth).strip()
        if module == 'Str':
            return _str(function, called)
        if module == 'ErsetzeZeichen' and function == 'main':
            name = called.get('1', '').strip()
            pairs = _replacements(self.pages.get('Modul:ErsetzeZeichen', ''), name) if re.fullmatch(r'\w+', name) else None
            if pairs is None:
                raise Unknown('#invoke:ErsetzeZeichen|' + name)
            word = called.get('2', '')
            for old, new in pairs:
                word = word.replace(old, new)
            return word
        raise Unknown('#invoke:%s|%s' % (module, function))
