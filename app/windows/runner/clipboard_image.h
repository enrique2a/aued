#ifndef RUNNER_CLIPBOARD_IMAGE_H_
#define RUNNER_CLIPBOARD_IMAGE_H_

#include <windows.h>

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

// An image on the clipboard: its bytes as a file, and their kind as a
// file extension ("png" or "bmp").
struct ClipboardImage {
  std::vector<uint8_t> bytes;
  std::string type;
};

// The image on the clipboard, such as a screenshot: its "PNG" format as
// it is (Snipping Tool and browsers put one there), else its bitmap
// (CF_DIB) as a .bmp file. None if there is no image or the clipboard
// can't be opened.
std::optional<ClipboardImage> ReadClipboardImage(HWND owner);

#endif  // RUNNER_CLIPBOARD_IMAGE_H_
