/**
 * A strict JSON parser that reproduces `serde_json`'s error vocabulary.
 *
 * `Config::validate()` rule 52 embeds the parse error in its message:
 *
 *   `ICE_SERVERS_JSON is not valid JSON: {e}`
 *
 * and `{e}` is `serde_json::Error`'s `Display`, which renders
 * `"<message> at line <l> column <c>"`. Node's `JSON.parse` reports a byte
 * offset and different wording, so the composed config error would drift. This
 * parser mirrors the `serde_json` (de.rs) error classes that real configuration
 * mistakes produce, verified against the Rust binary as an oracle:
 *
 *   expected ident / expected value / expected `:` / expected `,` or `]`
 *   expected `,` or `}` / key must be a string / trailing comma
 *   trailing characters / invalid number / number out of range
 *   invalid escape / unexpected end of hex escape
 *   lone leading surrogate in hex escape
 *   control character (\u0000-\u001F) found while parsing a string
 *   EOF while parsing a value / a list / an object / a string
 *
 * Column semantics match serde_json: for a character-level rejection the column
 * is the 1-based position of the offending character; for an end-of-input
 * rejection it is the 1-based position of the last consumed character.
 */

/** A parse failure carrying serde_json's message plus its line/column. */
export class JsonSyntaxError extends Error {
  readonly line: number;
  readonly column: number;

  constructor(
    readonly detail: string,
    line: number,
    column: number,
  ) {
    super(`${detail} at line ${line} column ${column}`);
    this.name = 'JsonSyntaxError';
    this.line = line;
    this.column = column;
  }
}

export type JsonParseResult = { ok: true; value: unknown } | { ok: false; error: JsonSyntaxError };

class Parser {
  private index = 0;

  constructor(private readonly text: string) {}

  parse(): unknown {
    this.skipWhitespace();
    const value = this.parseValue();
    this.skipWhitespace();
    if (this.index < this.text.length) {
      this.failAt(this.index, 'trailing characters');
    }
    return value;
  }

  /** Report at the 1-based position of `charIndex`. */
  private failAt(charIndex: number, message: string): never {
    let line = 1;
    let lastNewline = -1;
    for (let i = 0; i < charIndex && i < this.text.length; i += 1) {
      if (this.text[i] === '\n') {
        line += 1;
        lastNewline = i;
      }
    }
    const column = charIndex - lastNewline;
    throw new JsonSyntaxError(message, line, column);
  }

  /** Report at the last consumed character (the end-of-input convention). */
  private failEof(message: string): never {
    const consumed = Math.min(this.index, this.text.length);
    this.failAt(Math.max(consumed - 1, 0), message);
  }

  private skipWhitespace(): void {
    for (;;) {
      const char = this.text[this.index];
      if (char !== ' ' && char !== '\t' && char !== '\n' && char !== '\r') return;
      this.index += 1;
    }
  }

  private parseValue(): unknown {
    const char = this.text[this.index];
    if (char === undefined) {
      this.failEof('EOF while parsing a value');
    }
    switch (char) {
      case '{':
        return this.parseObject();
      case '[':
        return this.parseArray();
      case '"':
        return this.parseString();
      case 't':
        this.expectIdent('true');
        return true;
      case 'f':
        this.expectIdent('false');
        return false;
      case 'n':
        this.expectIdent('null');
        return null;
      default:
        if (char === '-' || (char >= '0' && char <= '9')) {
          return this.parseNumber();
        }
        this.failAt(this.index, 'expected value');
    }
  }

  private expectIdent(ident: string): void {
    for (const expected of ident) {
      const actual = this.text[this.index];
      if (actual === undefined) {
        this.failEof('EOF while parsing a value');
      }
      if (actual !== expected) {
        this.failAt(this.index, 'expected ident');
      }
      this.index += 1;
    }
  }

  private parseObject(): Record<string, unknown> {
    this.index += 1; // consume '{'
    const out: Record<string, unknown> = {};
    this.skipWhitespace();
    if (this.text[this.index] === '}') {
      this.index += 1;
      return out;
    }
    for (;;) {
      this.skipWhitespace();
      if (this.text[this.index] === undefined) {
        this.failEof('EOF while parsing an object');
      }
      const char = this.text[this.index];
      if (char === undefined) {
        this.failEof('EOF while parsing an object');
      }
      if (char !== '"') {
        this.failAt(this.index, 'key must be a string');
      }
      const key = this.parseString();
      this.skipWhitespace();
      const colon = this.text[this.index];
      if (colon === undefined) {
        this.failEof('EOF while parsing an object');
      }
      if (colon !== ':') {
        this.failAt(this.index, 'expected `:`');
      }
      this.index += 1;
      this.skipWhitespace();
      out[key] = this.parseValue();
      this.skipWhitespace();
      const next = this.text[this.index];
      if (next === undefined) {
        this.failEof('EOF while parsing an object');
      }
      if (next === ',') {
        this.index += 1;
        this.skipWhitespace();
        if (this.text[this.index] === '}') {
          this.failAt(this.index, 'trailing comma');
        }
        continue;
      }
      if (next === '}') {
        this.index += 1;
        return out;
      }
      this.failAt(this.index, 'expected `,` or `}`');
    }
  }

  private parseArray(): unknown[] {
    this.index += 1; // consume '['
    const out: unknown[] = [];
    this.skipWhitespace();
    if (this.text[this.index] === ']') {
      this.index += 1;
      return out;
    }
    for (;;) {
      this.skipWhitespace();
      if (this.text[this.index] === undefined) {
        this.failEof('EOF while parsing a list');
      }
      out.push(this.parseValue());
      this.skipWhitespace();
      const next = this.text[this.index];
      if (next === undefined) {
        this.failEof('EOF while parsing a list');
      }
      if (next === ',') {
        this.index += 1;
        this.skipWhitespace();
        if (this.text[this.index] === ']') {
          this.failAt(this.index, 'trailing comma');
        }
        continue;
      }
      if (next === ']') {
        this.index += 1;
        return out;
      }
      this.failAt(this.index, 'expected `,` or `]`');
    }
  }

  private parseString(): string {
    this.index += 1; // consume opening quote
    let out = '';
    for (;;) {
      const char = this.text[this.index];
      if (char === undefined) {
        this.failEof('EOF while parsing a string');
      }
      if (char === '"') {
        this.index += 1;
        return out;
      }
      if (char === '\\') {
        out += this.parseEscape();
        continue;
      }
      const code = char.codePointAt(0) ?? 0;
      if (code < 0x20) {
        this.failAt(this.index, 'control character (\\u0000-\\u001F) found while parsing a string');
      }
      out += char;
      this.index += 1;
    }
  }

  private parseEscape(): string {
    this.index += 1; // consume '\'
    const char = this.text[this.index];
    if (char === undefined) {
      this.failEof('EOF while parsing a string');
    }
    switch (char) {
      case '"':
        this.index += 1;
        return '"';
      case '\\':
        this.index += 1;
        return '\\';
      case '/':
        this.index += 1;
        return '/';
      case 'b':
        this.index += 1;
        return '\b';
      case 'f':
        this.index += 1;
        return '\f';
      case 'n':
        this.index += 1;
        return '\n';
      case 'r':
        this.index += 1;
        return '\r';
      case 't':
        this.index += 1;
        return '\t';
      case 'u':
        return this.parseUnicodeEscape();
      default:
        this.failAt(this.index, 'invalid escape');
    }
  }

  /** Read the four hex digits of a `\u` escape, returning the code unit. */
  private readHexQuad(): number {
    this.index += 1; // consume 'u'
    let value = 0;
    for (let i = 0; i < 4; i += 1) {
      const char = this.text[this.index];
      if (char === undefined) {
        this.failEof('EOF while parsing a string');
      }
      const digit = Number.parseInt(char, 16);
      if (Number.isNaN(digit) || !/^[0-9a-fA-F]$/.test(char)) {
        this.failAt(this.index, 'invalid escape');
      }
      value = value * 16 + digit;
      this.index += 1;
    }
    return value;
  }

  private parseUnicodeEscape(): string {
    const first = this.readHexQuad();
    if (first >= 0xd800 && first <= 0xdbff) {
      // A leading surrogate must be followed by a trailing surrogate escape.
      const backslash = this.text[this.index];
      if (backslash === undefined) {
        this.failEof('EOF while parsing a string');
      }
      if (backslash !== '\\') {
        this.failAt(this.index, 'unexpected end of hex escape');
      }
      const marker = this.text[this.index + 1];
      if (marker !== 'u') {
        this.failAt(this.index + 1, 'unexpected end of hex escape');
      }
      this.index += 1; // consume '\'
      const second = this.readHexQuad();
      if (second < 0xdc00 || second > 0xdfff) {
        this.failAt(this.index - 1, 'lone leading surrogate in hex escape');
      }
      const combined = 0x10000 + ((first - 0xd800) << 10) + (second - 0xdc00);
      return String.fromCodePoint(combined);
    }
    if (first >= 0xdc00 && first <= 0xdfff) {
      this.failAt(this.index - 1, 'lone leading surrogate in hex escape');
    }
    return String.fromCharCode(first);
  }

  private parseNumber(): number {
    const start = this.index;
    if (this.text[this.index] === '-') {
      this.index += 1;
      const afterMinus = this.text[this.index];
      if (afterMinus === undefined) {
        this.failEof('EOF while parsing a value');
      }
      if (!(afterMinus >= '0' && afterMinus <= '9')) {
        this.failAt(this.index, 'expected value');
      }
    }
    const first = this.text[this.index];
    if (first === '0') {
      this.index += 1;
      const next = this.text[this.index];
      if (next !== undefined && next >= '0' && next <= '9') {
        this.failAt(this.index, 'invalid number');
      }
    } else if (first !== undefined && first >= '1' && first <= '9') {
      while (this.text[this.index] !== undefined && /[0-9]/.test(this.text[this.index] ?? '')) {
        this.index += 1;
      }
    } else {
      this.failAt(this.index, 'expected value');
    }
    if (this.text[this.index] === '.') {
      this.index += 1;
      const digit = this.text[this.index];
      if (digit === undefined) {
        this.failEof('EOF while parsing a value');
      }
      if (!(digit >= '0' && digit <= '9')) {
        this.failAt(this.index, 'invalid number');
      }
      while (this.text[this.index] !== undefined && /[0-9]/.test(this.text[this.index] ?? '')) {
        this.index += 1;
      }
    }
    const exponent = this.text[this.index];
    if (exponent === 'e' || exponent === 'E') {
      this.index += 1;
      const sign = this.text[this.index];
      if (sign === '+' || sign === '-') {
        this.index += 1;
      }
      const digit = this.text[this.index];
      if (digit === undefined) {
        this.failEof('EOF while parsing a value');
      }
      if (!(digit >= '0' && digit <= '9')) {
        this.failAt(this.index, 'invalid number');
      }
      while (this.text[this.index] !== undefined && /[0-9]/.test(this.text[this.index] ?? '')) {
        this.index += 1;
      }
    }
    const text = this.text.slice(start, this.index);
    const value = Number(text);
    if (!Number.isFinite(value)) {
      this.failAt(this.index - 1, 'number out of range');
    }
    return value;
  }
}

/** Parse `text` as JSON, returning serde_json's error text on failure. */
export function parseJsonStrict(text: string): JsonParseResult {
  try {
    return { ok: true, value: new Parser(text).parse() };
  } catch (err) {
    if (err instanceof JsonSyntaxError) {
      return { ok: false, error: err };
    }
    throw err;
  }
}
