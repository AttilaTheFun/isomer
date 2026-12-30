// The lines of a text, found without drawing it.
#ifndef ISO_TEXT_LINES_H
#define ISO_TEXT_LINES_H

#include <SDL2/SDL_ttf.h>

typedef struct {
  int start, end;  // its bytes in the text; the break after it is in neither
} IsoTextLine;

typedef struct {
  IsoTextLine *lines;
  int count, room;
  int width;  // of the widest line, in the font's pixels
} IsoTextLines;

// Breaks the NUL-ended `text` of `len` bytes at its line breaks, and between
// words where a line would be wider than `wrap` pixels (0: at its line breaks
// only), not counting the spaces after it. Each measure sees about a line's length, never the rest of the text,
// so the time grows with the text's length and not its square. `text` is
// changed while it runs, and as it was after. Free `lines`.
IsoTextLines iso_break_lines(TTF_Font *font, char *text, int len, int wrap);

// The text with a line break between those lines, to be drawn unwrapped.
// Free it. iso_joined_lines takes the lines found already.
char *iso_joined_lines(const char *text, int len, IsoTextLines lines);
char *iso_broken_text(TTF_Font *font, char *text, int len, int wrap);

// Whether a text is one to break into blocks: more than 2 KB or 64 lines, or
// so narrow a wrap that it could be taller than a GPU's texture. Quick, and
// says yes too early rather than too late.
int iso_is_long_text(TTF_Font *font, const char *text, int len, int wrap);

// A colour of some of a text's characters, counted in UTF-16 code units.
typedef struct {
  int start, end;
  double r, g, b, a;
} IsoTextColor;

// Colours a text drawn in white, unwrapped, from those `lines` of it: `drawn`
// (ABGR8888) in `base`, but the characters of each of the `count` colours, in
// order, in theirs. Writes premultiplied RGBA, drawn->w by drawn->h.
void iso_color_text(TTF_Font *font, char *text, IsoTextLines lines, SDL_Surface *drawn, IsoTextColor base,
                    const IsoTextColor *colors, int count, unsigned char *pixels);

// How tall SDL2_ttf draws a text of that many lines.
int iso_lines_height(TTF_Font *font, int count);

#endif
