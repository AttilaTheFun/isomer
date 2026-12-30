// A text's lines as iso_break_lines finds them: as many words in each as fit,
// the same ones when wrapped again at the width they have, and a long text's
// found in no time.
#include "linux/libraries/swift_ui/text_lines.h"

#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

static void expect(int got, int wanted, const char *text, int wrap, const char *what) {
  if (got == wanted) return;
  failures++;
  fprintf(stderr, "FAILED \"%.40s\" at %d: %s: %d, not %d\n", text, wrap, what, got, wanted);
}

static int widthOf(TTF_Font *font, const char *text, int start, int end) {
  int width = 0;
  char *piece = strndup(text + start, (size_t)(end - start));
  TTF_SizeUTF8(font, piece, &width, NULL);
  free(piece);
  return width;
}

static SDL_Rect drawnSize(TTF_Font *font, const char *text) {
  SDL_Color white = {255, 255, 255, 255};
  SDL_Surface *drawn = TTF_RenderUTF8_Blended_Wrapped(font, text, white, 0);
  SDL_Rect size = {0, 0, drawn->w, drawn->h};
  SDL_FreeSurface(drawn);
  return size;
}

static void breaksWell(TTF_Font *font, const char *text, int wrap) {
  int len = (int)strlen(text);
  char *copy = strdup(text);
  IsoTextLines found = iso_break_lines(font, copy, len, wrap);
  expect(strcmp(copy, text), 0, text, wrap, "the text is as it was");

  int widest = 0, at = 0;
  for (int i = 0; i < found.count; i++) {
    IsoTextLine line = found.lines[i];
    // Nothing but spaces and one line break is left out between two lines.
    int breaks = 0;
    for (; at < line.start; at++) {
      expect(text[at] == ' ' || text[at] == '\n', 1, text, wrap, "only spaces are left out");
      breaks += text[at] == '\n';
    }
    expect(breaks <= 1, 1, text, wrap, "one line break between two lines");
    at = line.end;
    int width = widthOf(font, text, line.start, line.end);
    if (width > widest) widest = width;
    // The next word would not have fitted.
    int next = i + 1 < found.count ? found.lines[i + 1].start : len;
    if (next < len && breaks == 0 && !memchr(text + line.end, '\n', (size_t)(next - line.end)) && next > line.end) {
      int word = next;
      while (word < len && text[word] != ' ' && text[word] != '\n') word++;
      expect(widthOf(font, text, line.start, word) > wrap, 1, text, wrap, "the next word does not fit");
    }
  }
  expect(found.width, widest, text, wrap, "as wide as the widest line");
  if (wrap > 0) expect(widest <= wrap, 1, text, wrap, "no line is wider than the wrap");

  // Drawn unwrapped it is as large as those lines, and wrapped at its own
  // width it has the same ones.
  char *broken = iso_broken_text(font, copy, len, wrap);
  SDL_Rect drawn = drawnSize(font, broken);
  expect(drawn.w, found.width, text, wrap, "the width drawn");
  expect(drawn.h, iso_lines_height(font, found.count), text, wrap, "the height drawn");
  char *again = iso_broken_text(font, copy, len, found.width);
  expect(strcmp(again, broken), 0, text, wrap, "the same lines at its own width");
  char *twice = iso_broken_text(font, broken, (int)strlen(broken), found.width);
  expect(strcmp(twice, broken), 0, text, wrap, "the same lines from its lines");
  free(twice);
  free(again);
  free(broken);
  free(found.lines);
  free(copy);
}

// What isn't long has a picture any GPU can hold.
static void isShortEnough(TTF_Font *font, char *text, int wrap) {
  int len = (int)strlen(text);
  if (iso_is_long_text(font, text, len, wrap)) return;
  IsoTextLines found = iso_break_lines(font, text, len, wrap);
  expect(iso_lines_height(font, found.count) <= 8192, 1, text, wrap, "a text not long is no taller than a texture");
  free(found.lines);
}

// Colours each character of a monospaced text in turn, over line breaks, a wrap
// and an emoji: its cell has that colour alone, and no other cell has it.
static void colorsItsOwn(TTF_Font *font) {
  // Each character's place: its first code unit, line and column. The third
  // line is wrapped after "over".
  const struct { int unit, units, line, column; } cells[] = {
      {0, 1, 0, 0}, {1, 1, 0, 1}, {3, 1, 0, 3}, {6, 1, 2, 0}, {8, 1, 2, 2}, {9, 1, 2, 3}, {10, 1, 2, 4},
      {11, 1, 2, 5}, {13, 1, 3, 0}, {14, 1, 3, 1}, {16, 2, 3, 3}, {18, 1, 3, 4}};
  char text[] = "\xC3\xA9g W\n\nM over it \xF0\x9F\x98\x80X";
  int cell = 0;
  TTF_GlyphMetrics(font, 'M', NULL, NULL, NULL, NULL, &cell);
  IsoTextLines lines = iso_break_lines(font, text, (int)strlen(text), cell * 7);
  expect(lines.count, 4, text, cell * 7, "four lines to colour");
  char *broken = iso_joined_lines(text, (int)strlen(text), lines);
  SDL_Color white = {255, 255, 255, 255};
  SDL_Surface *surf = TTF_RenderUTF8_Blended_Wrapped(font, broken, white, 0);
  SDL_Surface *drawn = SDL_ConvertSurfaceFormat(surf, SDL_PIXELFORMAT_ABGR8888, 0);
  unsigned char *pixels = malloc((size_t)drawn->w * drawn->h * 4);
  IsoTextColor blue = {0, 0, 0, 0, 1, 1};
  int skip = TTF_FontLineSkip(font);
  for (size_t i = 0; i < sizeof cells / sizeof *cells; i++) {
    // Two colours, one of them the character's; the other must not hide it.
    IsoTextColor red[] = {{cells[i].unit, cells[i].unit + cells[i].units, 1, 0, 0, 0.5}, {40, 50, 0, 1, 0, 1}};
    memset(pixels, 0xAA, (size_t)drawn->w * drawn->h * 4);
    iso_color_text(font, text, lines, drawn, blue, red, 2, pixels);
    int inside = 0, outside = 0, missing = 0, wrong = 0;
    for (int y = 0; y < drawn->h; y++) {
      for (int x = 0; x < drawn->w; x++) {
        const unsigned char *pixel = pixels + (y * drawn->w + x) * 4;
        int ink = ((const unsigned char *)drawn->pixels)[y * drawn->pitch + x * 4 + 3];
        int own = y / skip == cells[i].line && x >= cells[i].column * cell && x < (cells[i].column + 1) * cell;
        // A pixel beside a cell can be the neighbour's: edges are not judged.
        int edge = x % cell == 0 || x % cell == cell - 1;
        if (ink < 8 || edge) continue;
        if (pixel[0]) own ? inside++ : outside++;
        if (own && pixel[2]) missing++;
        int alpha = pixel[0] ? (ink + 1) / 2 : ink;
        if (abs(pixel[3] - alpha) > 1 || abs(pixel[0] + pixel[1] + pixel[2] - pixel[3]) > 1) wrong++;
      }
    }
    char what[64];
    snprintf(what, sizeof what, "character %zu", i);
    expect(inside > 0, 1, what, 0, "is coloured");
    expect(outside, 0, what, 0, "colours no other");
    expect(missing, 0, what, 0, "is coloured whole");
    expect(wrong, 0, what, 0, "is as opaque as its colour");
  }
  free(pixels);
  free(broken);
  free(lines.lines);
  SDL_FreeSurface(surf);
  SDL_FreeSurface(drawn);
}

static char *repeated(const char *piece, int times) {
  size_t each = strlen(piece);
  char *all = malloc(each * (size_t)times + 1);
  for (int i = 0; i < times; i++) memcpy(all + each * (size_t)i, piece, each);
  all[each * (size_t)times] = 0;
  return all;
}

// A long text: how many lines, and within a second.
static void isQuick(TTF_Font *font, const char *piece, int times, int wrap, int atLeast, const char *what) {
  char *text = repeated(piece, times);
  Uint64 began = SDL_GetPerformanceCounter();
  IsoTextLines found = iso_break_lines(font, text, (int)strlen(text), wrap);
  int took = (int)((SDL_GetPerformanceCounter() - began) * 1000 / SDL_GetPerformanceFrequency());
  fprintf(stderr, "%s: %d lines in %d ms\n", what, found.count, took);
  expect(found.count >= atLeast, 1, text, wrap, "enough lines");
  expect(took < 1000, 1, text, wrap, "within a second");
  free(found.lines);
  free(text);
}

// A font as the renderer opens it.
static TTF_Font *fontOf(const char *file, int size) {
  char path[96];
  snprintf(path, sizeof path, "/usr/share/fonts/truetype/dejavu/%s", file);
  TTF_Font *font = TTF_OpenFont(path, size);
  if (!font) return NULL;
  TTF_SetFontHinting(font, TTF_HINTING_LIGHT);
#if SDL_TTF_VERSION_ATLEAST(2, 24, 0)
  TTF_SetFontLineSkip(font, (size * 13 + 5) / 10);
#endif
  return font;
}

int main(void) {
  if (TTF_Init() != 0) return 2;
  const char *words = "The quick brown fox jumps over the lazy dog, then sleeps. ";
  const char *texts[] = {
      words,
      "The quick brown fox jumps over the lazy dog, then sleeps. The dog does not. It barks, and wakes the fox",
      "Two lines\nand a paragraph that wraps because it is longer than its box",
      "// Snow 1\n// Snow 1477\n// Snow 2",
      "one\ntwo\n\nfour",
      "one\ntwo\n",
      "\n\none\n\n",
      "one two three  four   five",
      "    indented, and longer than the line it is on",
      "\xC3\xA9t\xC3\xA9 \xE2\x82\xAC na\xC3\xAFve \xC3\xA9t\xC3\xA9 \xE2\x82\xAC na\xC3\xAFve caf\xC3\xA9s",
      "incomprehensibilitiesincomprehensibilities and more",
  };
  for (int size = 11; size <= 34; size += 23) {
    TTF_Font *font = fontOf("DejaVuSans.ttf", size);
    if (!font) return 2;
    for (size_t i = 0; i < sizeof texts / sizeof *texts; i++) {
      breaksWell(font, texts[i], 0);
      for (int wrap = size * 2; wrap <= size * 50; wrap += size / 8) breaksWell(font, texts[i], wrap);
    }
    const char *pieces[] = {"W", "W ", "W i ", "ii\n", "\xE2\x82\xAC", "word and "};
    for (size_t i = 0; i < sizeof pieces / sizeof *pieces; i++) {
      for (int times = 8; times <= 2048; times *= 2) {
        char *text = repeated(pieces[i], times);
        for (int wrap = 1; wrap <= 1000; wrap += wrap / 4 + 1) isShortEnough(font, text, wrap);
        free(text);
      }
    }
    // One letter a line: long. A paragraph as usual: not.
    char *narrow = repeated("W", 1024);
    expect(iso_is_long_text(font, narrow, 1024, size + 2), 1, narrow, size + 2, "a narrow column is long");
    free(narrow);
    char *usual = repeated(words, 10);
    expect(iso_is_long_text(font, usual, (int)strlen(usual), size * 30), 0, usual, size * 30, "a paragraph is not");
    free(usual);
    TTF_CloseFont(font);
  }

  TTF_Font *font = fontOf("DejaVuSans.ttf", 13);
  if (!font) return 2;
  isQuick(font, "// Snow\n", 8300, 760, 8300, "a listing");
  isQuick(font, "// Snow\n", 8300, 0, 8300, "a listing, not wrapped");
  isQuick(font, words, 2000, 760, 800, "one long paragraph");
  isQuick(font, "x", 60000, 760, 400, "one long word");

  TTF_CloseFont(font);

  TTF_Font *monospaced = fontOf("DejaVuSansMono.ttf", 20);
  if (!monospaced) return 2;
  colorsItsOwn(monospaced);
  TTF_CloseFont(monospaced);
  TTF_Quit();
  if (!failures) fprintf(stderr, "all well\n");
  return failures ? 1 : 0;
}
