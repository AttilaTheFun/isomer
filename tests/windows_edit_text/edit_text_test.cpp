#include <algorithm>
#include <cstdio>
#include <random>
#include <string>
#include <vector>

#include "windows/libraries/swift_ui/edit_text.h"

namespace {

using Text = std::u16string;
using Edit = isomer::EditText<char16_t>;

int failures = 0;

std::string printable(const Text& text) {
  std::string out;
  char unit[8];
  for (char16_t c : text) {
    if (c >= 0x20 && c < 0x7F) {
      out += static_cast<char>(c);
    } else {
      std::snprintf(unit, sizeof unit, "\\%04X", static_cast<unsigned>(c));
      out += unit;
    }
  }
  return out;
}

void expect(const char* what, const Text& got, const Text& want) {
  if (got == want) return;
  ++failures;
  std::fprintf(stderr, "%s: got \"%s\", want \"%s\"\n", what, printable(got).c_str(), printable(want).c_str());
}

// Replaces `length` of the control's units at `at`, as typing would.
Text typed(const Edit& edit, size_t at, size_t length, const Text& text) {
  Text control = edit.shown();
  return control.replace(at, length, text);
}

void lineEndings() {
  Edit edit;
  edit.begin(u"a\nb\nc", true);
  expect("LF is shown as CRLF", edit.shown(), u"a\r\nb\r\nc");
  expect("typing keeps LF", edit.changed(typed(edit, 3, 0, u"x")), u"a\nxb\nc");
  expect("Return in an LF text", edit.changed(typed(edit, 1, 0, u"\r\n")), u"a\n\nxb\nc");
  expect("a break deleted", edit.changed(typed(edit, 1, 2, u"")), u"a\nxb\nc");

  edit.begin(u"a\r\nb\r\nc", true);
  expect("CRLF is shown as it is", edit.shown(), u"a\r\nb\r\nc");
  expect("typing keeps CRLF", edit.changed(typed(edit, 3, 0, u"x")), u"a\r\nxb\r\nc");
  expect("Return in a CRLF text", edit.changed(typed(edit, 3, 0, u"\r\n")), u"a\r\n\r\nxb\r\nc");
  expect("a CRLF deleted", edit.changed(typed(edit, 1, 2, u"")), u"a\r\nxb\r\nc");

  edit.begin(u"a\r\nb\nc", true);
  expect("mixed line endings stay", edit.changed(typed(edit, 6, 0, u"x")), u"a\r\nb\nxc");

  edit.begin(u"", true);
  expect("the first Return", edit.changed(u"\r\n"), u"\n");
  expect("after it", edit.changed(u"\r\nx"), u"\nx");
}

void nulls() {
  const Text text(u"a\0b\0\0c", 6);
  Edit edit;
  edit.begin(text, false);
  expect("a null is shown", edit.shown(), u"a\u2400b\u2400\u2400c");
  expect("typing keeps nulls", edit.changed(typed(edit, 6, 0, u"x")), text + u"x");
  expect("one null deleted", edit.changed(typed(edit, 1, 1, u"")), Text(u"ab\0\0cx", 6));
  expect("and undone", edit.changed(typed(edit, 1, 0, u"\u2400")), text + u"x");

  edit.begin(Text(u"\u2400\0", 2), false);
  expect("the symbol itself", edit.shown(), u"\u2400\uE000");
  expect("stays one", edit.changed(typed(edit, 2, 0, u"x")), Text(u"\u2400\0x", 3));

  edit.begin(u"\u2400", false);
  expect("without a null nothing is translated", edit.changed(u"\u2400\u2400"), u"\u2400\u2400");
}

void others() {
  Edit edit;
  edit.begin(u"\U0001F310\U0001F311", false);
  expect("an emoji for one sharing its first half", edit.changed(u"\U0001F312\U0001F311"), u"\U0001F312\U0001F311");
  expect("everything deleted", edit.changed(u""), u"");
  expect("typed again", edit.changed(u"q"), u"q");

  edit.begin(u"one\ntwo", true);
  edit.holds(u"one\r\nt");
  expect("what the control doesn't hold is kept", edit.changed(u"one\r\ntx"), u"one\ntxwo");

  edit.begin(u"secret", false);
  edit.end();
  expect("nothing is left", edit.original() + edit.shown(), u"");
}

// Random edits against a model: a list of characters, each with the control's
// and the original's spelling, edited by whole characters as a person does.
void randomEdits() {
  struct Character { Text shown, original; };
  std::mt19937 random(7);
  auto below = [&](size_t n) { return static_cast<size_t>(random() % n); };
  for (int round = 0; round < 3000 && failures == 0; ++round) {
    const bool crlf = below(2) == 0;
    const Character lineBreak = {u"\r\n", crlf ? u"\r\n" : u"\n"};
    // Every spelling differs, as a repeated break can't be told from its neighbour.
    const Character kinds[] = {{u"a", u"a"}, {u"b", u"b"}, lineBreak, {u"\u2400", Text(1, u'\0')}};
    std::vector<Character> model = {lineBreak, kinds[3]};
    for (size_t i = below(12); i > 0; --i) model.push_back(kinds[below(4)]);
    auto join = [&](Text Character::*side) {
      Text all;
      for (const Character& c : model) all += c.*side;
      return all;
    };
    Edit edit;
    edit.begin(join(&Character::original), true);
    expect("random: shown", edit.shown(), join(&Character::shown));
    for (int step = 0; step < 12; ++step) {
      const size_t at = below(model.size() + 1), removed = below(std::min<size_t>(3, model.size() - at) + 1);
      std::vector<Character> added;
      for (size_t i = below(3); i > 0; --i) added.push_back(kinds[below(4)]);
      model.erase(model.begin() + at, model.begin() + at + removed);
      model.insert(model.begin() + at, added.begin(), added.end());
      expect("random: edited", edit.changed(join(&Character::shown)), join(&Character::original));
    }
  }
}

}  // namespace

int main() {
  lineEndings();
  nulls();
  others();
  randomEdits();
  if (failures == 0) std::puts("edit_text: all passed");
  return failures == 0 ? 0 : 1;
}
