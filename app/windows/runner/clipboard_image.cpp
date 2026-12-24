#include "clipboard_image.h"

#include <cstring>

namespace {

// The bytes of clipboard data `handle`, as they are.
std::vector<uint8_t> Bytes(HANDLE handle) {
  std::vector<uint8_t> bytes;
  if (handle == nullptr) return bytes;
  const SIZE_T size = GlobalSize(handle);
  const auto* data = static_cast<const uint8_t*>(GlobalLock(handle));
  if (data != nullptr && size > 0) bytes.assign(data, data + size);
  if (data != nullptr) GlobalUnlock(handle);
  return bytes;
}

// A CF_DIB bitmap made a .bmp file: the file header the clipboard leaves
// out, before the header, masks, colors and pixels it has.
std::vector<uint8_t> BmpFile(const std::vector<uint8_t>& dib) {
  if (dib.size() < sizeof(BITMAPINFOHEADER)) return {};
  const auto* info = reinterpret_cast<const BITMAPINFOHEADER*>(dib.data());
  DWORD colors = info->biClrUsed;
  if (colors == 0 && info->biBitCount <= 8) colors = 1u << info->biBitCount;
  // Three masks follow a plain header for BI_BITFIELDS.
  const DWORD masks = info->biSize == sizeof(BITMAPINFOHEADER) &&
                              info->biCompression == BI_BITFIELDS
                          ? 3 * sizeof(DWORD)
                          : 0;
  BITMAPFILEHEADER file = {};
  file.bfType = 0x4D42;  // "BM"
  file.bfSize = static_cast<DWORD>(sizeof(file) + dib.size());
  file.bfOffBits = static_cast<DWORD>(sizeof(file) + info->biSize + masks +
                                      colors * sizeof(RGBQUAD));
  std::vector<uint8_t> bytes(sizeof(file));
  memcpy(bytes.data(), &file, sizeof(file));
  bytes.insert(bytes.end(), dib.begin(), dib.end());
  return bytes;
}

}  // namespace

std::optional<ClipboardImage> ReadClipboardImage(HWND owner) {
  const UINT png = RegisterClipboardFormatW(L"PNG");
  const bool has_png = png != 0 && IsClipboardFormatAvailable(png);
  if (!has_png && !IsClipboardFormatAvailable(CF_DIB)) return std::nullopt;
  if (!OpenClipboard(owner)) return std::nullopt;
  ClipboardImage image;
  if (has_png) {
    image.bytes = Bytes(GetClipboardData(png));
    image.type = "png";
  }
  if (image.bytes.empty() && IsClipboardFormatAvailable(CF_DIB)) {
    image.bytes = BmpFile(Bytes(GetClipboardData(CF_DIB)));
    image.type = "bmp";
  }
  CloseClipboard();
  if (image.bytes.empty()) return std::nullopt;
  return image;
}
