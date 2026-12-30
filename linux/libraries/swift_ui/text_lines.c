#include "text_lines.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

static void addLine(IsoTextLines *found, int start, int end, int width) {
  if (found->count == found->room) {
    found->room = found->room ? found->room * 2 : 64;
    found->lines = realloc(found->lines, (size_t)found->room * sizeof(IsoTextLine));
    if (!found->lines) abort();
  }
  found->lines[found->count++] = (IsoTextLine){start, end};
  if (width > found->width) found->width = width;
}

// The start of the character at or before `at`.
static int characterStart(const char *text, int from, int at) {
  while (at > from && ((unsigned char)text[at] & 0xC0) == 0x80) at--;
  return at;
}

// How many bytes from `start` the first `characters` take, up to `end`.
static int bytesOf(const char *text, int start, int end, int characters) {
  int at = start;
  while (at < end && characters-- > 0) {
    at++;
    while (at < end && ((unsigned char)text[at] & 0xC0) == 0x80) at++;
  }
  return at - start;
}

// What fits in `wrap` pixels of text[start..<end]: its bytes, and its width.
static int fitting(TTF_Font *font, char *text, int start, int end, int wrap, int *width) {
  int characters = 0;
  char kept = text[end];
  text[end] = 0;
  int failed = TTF_MeasureUTF8(font, text + start, wrap, width, &characters);
  text[end] = kept;
  return failed ? end - start : bytesOf(text, start, end, characters);
}

static int widthOf(TTF_Font *font, char *text, int start, int end) {
  int width = 0;
  char kept = text[end];
  text[end] = 0;
  TTF_SizeUTF8(font, text + start, &width, NULL);
  text[end] = kept;
  return width;
}

IsoTextLines iso_break_lines(TTF_Font *font, char *text, int len, int wrap) {
  IsoTextLines found = {0};
  int looked = 64;  // how far to look for a line's end: a bit past the last one's
  // A line break at the very end begins no line, as SDL2_ttf draws it.
  for (int start = 0; start < len;) {
    char *newline = memchr(text + start, '\n', (size_t)(len - start));
    int end = newline ? (int)(newline - text) : len;
    int next = end + 1;
    if (end > start && text[end - 1] == '\r') end--;
    if (end == start) addLine(&found, start, end, 0);
    while (start < end) {
      int width = 0;
      if (wrap <= 0) {
        addLine(&found, start, end, widthOf(font, text, start, end));
        break;
      }
      int until = end - start <= looked ? end : characterStart(text, start, start + looked);
      int fits = fitting(font, text, start, until, wrap, &width);
      if (start + fits >= until) {
        if (until < end) {  // all of it fits: look further
          looked *= 2;
          continue;
        }
        addLine(&found, start, end, width);
        break;
      }
      // Break after the last word that fits. The spaces after it need no
      // room and begin no line, so that a text wrapped again at its own width
      // keeps its lines (SDL2_ttf's own wrapping does not). A word wider than
      // the line is broken inside, by a character at least.
      int space = start + fits;
      while (space > start && text[space] != ' ') space--;
      if (space > start) {
        int last = space;
        while (last > start && text[last - 1] == ' ') last--;
        if (last == start) last = space;
        addLine(&found, start, last, widthOf(font, text, start, last));
        start = space + 1;
        while (start < end && text[start] == ' ') start++;
      } else {
        if (fits == 0) fits = bytesOf(text, start, end, 1);
        addLine(&found, start, start + fits, width);
        start += fits;
      }
      looked = fits * 2 + 32;
    }
    start = next;
  }
  return found;
}

char *iso_joined_lines(const char *text, int len, IsoTextLines found) {
  char *broken = malloc((size_t)len + (size_t)found.count + 1);
  if (!broken) abort();
  size_t at = 0;
  for (int i = 0; i < found.count; i++) {
    size_t bytes = (size_t)(found.lines[i].end - found.lines[i].start);
    memcpy(broken + at, text + found.lines[i].start, bytes);
    at += bytes;
    broken[at++] = '\n';
  }
  // Not after the last one: SDL2_ttf would make the text wider by it. But an
  // empty last line is there only with its line break.
  if (at > 1 && broken[at - 2] != '\n') at--;
  broken[at] = 0;
  return broken;
}

char *iso_broken_text(TTF_Font *font, char *text, int len, int wrap) {
  IsoTextLines found = iso_break_lines(font, text, len, wrap);
  char *broken = iso_joined_lines(text, len, found);
  free(found.lines);
  return broken;
}

int iso_lines_height(TTF_Font *font, int count) {
  int height = TTF_FontHeight(font), skip = TTF_FontLineSkip(font);
  return (count > 1 ? count - 1 : 0) * skip + (height > skip ? height : skip);
}

int iso_is_long_text(TTF_Font *font, const char *text, int len, int wrap) {
  if (len > 2048) return 1;
  int lines = 1;
  for (int i = 0; i < len; i++) lines += text[i] == '\n';
  if (lines > 65) return 1;
  if (wrap <= 0) return 0;
  // No character is wider than the font is tall for each of its bytes, and two
  // lines after each other hold more than one line's width, or a character each.
  int tall = TTF_FontHeight(font);
  long wrapped = 2L * len * tall / wrap + 1;
  lines += (int)(wrapped < len ? wrapped : len);
  return iso_lines_height(font, lines) > 8192;
}

void iso_color_text(TTF_Font *font, char *text, IsoTextLines lines, SDL_Surface *drawn, IsoTextColor base,
                    const IsoTextColor *colors, int count, unsigned char *pixels) {
  int skip = TTF_FontLineSkip(font);
  // Which colour each column of the line has.
  const IsoTextColor **columns = malloc((size_t)(drawn->w ? drawn->w : 1) * sizeof *columns);
  if (!columns) abort();
  int byte = 0, unit = 0, next = 0;
  for (int i = 0; i < lines.count; i++) {
    IsoTextLine line = lines.lines[i];
    for (int x = 0; x < drawn->w; x++) columns[x] = &base;
    // From the text's start to the line's end: a character of up to three
    // bytes is one code unit, one of four is two.
    int from = -1;  // where the colour `next` begins in this line
    for (; byte <= line.end; byte++) {
      unsigned char c = (unsigned char)text[byte];
      if ((c & 0xC0) == 0x80 && byte < line.end) continue;
      while (next < count) {
        const IsoTextColor *color = &colors[next];
        if (from < 0 && byte >= line.start && unit >= color->start && unit < color->end) from = byte;
        if (from >= 0 && (unit >= color->end || byte == line.end)) {
          int left = from > line.start ? widthOf(font, text, line.start, from) : 0;
          int right = byte == line.end ? drawn->w : widthOf(font, text, line.start, byte);
          for (int x = left; x < right && x < drawn->w; x++) columns[x] = color;
          from = -1;
        }
        if (unit < color->end) break;
        next++;
      }
      if (byte == line.end) break;
      unit += c >= 0xF0 ? 2 : 1;
    }
    int bottom = i + 1 < lines.count ? (i + 1) * skip : drawn->h;
    for (int y = i * skip; y < bottom && y < drawn->h; y++) {
      const unsigned char *from_row = (const unsigned char *)drawn->pixels + (size_t)y * drawn->pitch;
      unsigned char *to_row = pixels + (size_t)y * drawn->w * 4;
      for (int x = 0; x < drawn->w; x++) {
        double alpha = from_row[x * 4 + 3] / 255.0 * columns[x]->a;
        to_row[x * 4 + 0] = (unsigned char)lround(columns[x]->r * 255 * alpha);
        to_row[x * 4 + 1] = (unsigned char)lround(columns[x]->g * 255 * alpha);
        to_row[x * 4 + 2] = (unsigned char)lround(columns[x]->b * 255 * alpha);
        to_row[x * 4 + 3] = (unsigned char)lround(alpha * 255);
      }
    }
  }
  free(columns);
}
