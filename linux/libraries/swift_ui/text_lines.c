#include "text_lines.h"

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

char *iso_broken_text(TTF_Font *font, char *text, int len, int wrap) {
  IsoTextLines found = iso_break_lines(font, text, len, wrap);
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
