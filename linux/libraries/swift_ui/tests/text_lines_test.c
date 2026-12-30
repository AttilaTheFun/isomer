// The lines iso_break_lines finds are those SDL2_ttf draws, for texts short
// enough to draw, and a long text's are found in no time.
#include "linux/libraries/swift_ui/text_lines.h"

#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

static void expect(int ok, const char *what, int got, int wanted) {
  if (ok) return;
  failures++;
  fprintf(stderr, "FAILED %s: %d, not %d\n", what, got, wanted);
}

// Its lines joined by line breaks are drawn as tall as the text itself.
static void sameAsDrawn(TTF_Font *font, const char *text, int wrap, const char *what) {
  int len = (int)strlen(text);
  char *copy = strdup(text);
  IsoTextLines found = iso_break_lines(font, copy, len, wrap);
  expect(strcmp(copy, text) == 0, "the text is as it was", 0, 0);
  SDL_Color white = {255, 255, 255, 255};
  SDL_Surface *drawn = TTF_RenderUTF8_Blended_Wrapped(font, text, white, (Uint32)wrap);
  SDL_Surface *one = TTF_RenderUTF8_Blended_Wrapped(font, "A", white, 0);
  SDL_Surface *two = TTF_RenderUTF8_Blended_Wrapped(font, "A\nA", white, 0);
  int lines = (drawn->h - one->h) / (two->h - one->h) + 1;
  expect(found.count == lines, what, found.count, lines);
  if (wrap > 0) expect(found.width <= wrap, "no line is wider than the wrap", found.width, wrap);
  SDL_FreeSurface(drawn);
  SDL_FreeSurface(one);
  SDL_FreeSurface(two);
  free(found.lines);
  free(copy);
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
  expect(found.count >= atLeast, what, found.count, atLeast);
  expect(took < 1000, what, took, 1000);
  free(found.lines);
  free(text);
}

int main(void) {
  if (TTF_Init() != 0) return 2;
  TTF_Font *font = TTF_OpenFont("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 13);
  if (!font) return 2;
  TTF_SetFontHinting(font, TTF_HINTING_LIGHT);

  const char *words = "The quick brown fox jumps over the lazy dog, then sleeps. ";
  char *some = repeated(words, 12);
  for (int wrap = 90; wrap <= 610; wrap++) {
    char what[32];
    snprintf(what, sizeof what, "words, %d wide", wrap);
    sameAsDrawn(font, some, wrap, what);
  }
  sameAsDrawn(font, "one\ntwo\n\nfour", 0, "line breaks");
  sameAsDrawn(font, "one\ntwo\n\nfour", 300, "line breaks, wrapped");
  sameAsDrawn(font, "one\ntwo\n", 0, "a line break at the end");
  sameAsDrawn(font, "one\ntwo\n\n", 300, "two line breaks at the end, wrapped");
  sameAsDrawn(font, "one two three  four   five", 40, "more than one space");
  char *accents = repeated("\xC3\xA9t\xC3\xA9 \xE2\x82\xAC na\xC3\xAFve ", 30);
  sameAsDrawn(font, accents, 240, "characters of more than a byte");
  char *word = repeated("incomprehensibilities", 12);
  sameAsDrawn(font, word, 200, "a word wider than the line");

  isQuick(font, "// Snow\n", 8300, 760, 8300, "a listing");
  isQuick(font, "// Snow\n", 8300, 0, 8300, "a listing, not wrapped");
  isQuick(font, words, 2000, 760, 800, "one long paragraph");
  isQuick(font, "x", 60000, 760, 400, "one long word");

  free(some);
  free(accents);
  free(word);
  TTF_CloseFont(font);
  TTF_Quit();
  if (!failures) fprintf(stderr, "all as drawn\n");
  return failures ? 1 : 0;
}
