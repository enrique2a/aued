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

// Copy image: the image file `bytes`, of the kind `type` ("png", "jpg"…),
// on the clipboard as a bitmap (CF_DIB) that every program reads, and a
// PNG one as it is in the "PNG" format too, keeping its transparency.
// False if Windows can't read the image or the clipboard can't be opened.
bool WriteClipboardImage(HWND owner, const std::vector<uint8_t>& bytes,
                         const std::string& type);

#endif  // RUNNER_CLIPBOARD_IMAGE_H_
