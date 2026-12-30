// The text a Win32 EDIT control edits, kept beside the control.
//
// The control can't hold every text: it takes a null-terminated string, so a
// null character would end it there, and it breaks lines at CRLF alone. What
// it is given is therefore a rendering of the text (nulls as a visible
// stand-in, LF as CRLF), and reading the whole of it back would change parts
// nobody edited: the text after a null gone, a Windows file's CRLFs turned
// into LFs. So an edit is found by comparing the control's text before and
// after it, and only that part is copied into the original.
//
// Portable C++ without windows.h, so tests run anywhere: `C` is the control's
// UTF-16 unit, wchar_t on Windows and char16_t in the tests.

#ifndef ISOMER_WINDOWS_EDIT_TEXT_H_
#define ISOMER_WINDOWS_EDIT_TEXT_H_

#include <algorithm>
#include <cstddef>
#include <string>
#include <utility>
#include <vector>

namespace isomer {

template <class C>
class EditText {
 public:
  using String = std::basic_string<C>;

  // Starts editing `text`. `shown()` is then what to give the control.
  void begin(String text, bool multiline) {
    multiline_ = multiline;
    original_ = std::move(text);
    const size_t line = original_.find(C('\n'));
    crlf_ = line != String::npos && line > 0 && original_[line - 1] == C('\r');
    // U+2400 is the symbol for a null; a text with one of its own gets
    // another character, so that the two can't be mistaken for each other.
    stand_in_ = 0;
    if (original_.find(C(0)) != String::npos) {
      stand_in_ = C(0x2400);
      if (original_.find(stand_in_) != String::npos) stand_in_ = C(0xE000);
      while (original_.find(stand_in_) != String::npos) ++stand_in_;
    }
    shown_.clear();
    starts_.clear();
    shown_.reserve(original_.size());
    starts_.reserve(original_.size() + 1);
    for (size_t i = 0; i < original_.size(); ++i) {
      const C c = original_[i];
      if (multiline_ && c == C('\n') && (i == 0 || original_[i - 1] != C('\r'))) show(C('\r'), i);
      show(c == 0 ? stand_in_ : c, i);
    }
    starts_.push_back(original_.size());
  }

  // What the control really holds after being given `shown()`: if it kept
  // only the beginning, the rest is not lost, only not editable.
  void holds(const String& control) {
    if (control.size() >= shown_.size() || shown_.compare(0, control.size(), control) != 0) return;
    shown_.resize(control.size());
    starts_.resize(control.size() + 1);
  }

  // The control's text after an edit: the original with the same edit.
  const String& changed(const String& control) {
    const size_t before = shown_.size(), after = control.size();
    size_t head = 0, tail = 0;
    const size_t shorter = std::min(before, after);
    while (head < shorter && shown_[head] == control[head]) ++head;
    while (tail < shorter - head && shown_[before - 1 - tail] == control[after - 1 - tail]) ++tail;
    // A line break is one character: never half of it.
    if (head > 0 && shown_[head - 1] == C('\r') &&
        ((head < before && shown_[head] == C('\n')) || (head < after && control[head] == C('\n')))) --head;
    if (tail > 0 && shown_[before - tail] == C('\n') &&
        ((before > tail && shown_[before - tail - 1] == C('\r')) ||
         (after > tail && control[after - tail - 1] == C('\r')))) --tail;

    const size_t from = starts_[head], to = starts_[before - tail];
    String text;
    std::vector<size_t> starts;
    for (size_t i = head; i < after - tail; ++i) {
      C c = control[i];
      starts.push_back(from + text.size());
      if (multiline_ && !crlf_ && c == C('\r') && i + 1 < after - tail && control[i + 1] == C('\n')) continue;
      if (stand_in_ != 0 && c == stand_in_) c = 0;
      text += c;
    }
    const size_t end = from + text.size();
    for (size_t i = before - tail; i < starts_.size(); ++i) starts_[i] = starts_[i] - to + end;
    starts_.erase(starts_.begin() + head, starts_.begin() + (before - tail));
    starts_.insert(starts_.begin() + head, starts.begin(), starts.end());
    original_.replace(from, to - from, text);
    shown_ = control;
    return original_;
  }

  const String& shown() const { return shown_; }
  const String& original() const { return original_; }

  // Nothing is edited any more.
  void end() { *this = EditText(); }

 private:
  void show(C c, size_t start) {
    shown_ += c;
    starts_.push_back(start);
  }

  String original_, shown_;
  // Where each of the control's units starts in the original, and its end.
  std::vector<size_t> starts_ = {0};
  C stand_in_ = 0;
  bool multiline_ = false;
  bool crlf_ = false;
};

}  // namespace isomer

#endif  // ISOMER_WINDOWS_EDIT_TEXT_H_
