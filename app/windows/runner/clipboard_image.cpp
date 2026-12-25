#include "clipboard_image.h"

#include <wincodec.h>
#include <wrl/client.h>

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

// The image file `bytes` (PNG, JPEG, GIF, BMP…, as Windows reads them)
// as a CF_DIB bitmap: a header and its 32-bit pixels, bottom-up. Empty if
// it can't be read.
std::vector<uint8_t> DibOf(const std::vector<uint8_t>& bytes) {
  using Microsoft::WRL::ComPtr;
  if (bytes.empty() || bytes.size() > MAXDWORD) return {};
  ComPtr<IWICImagingFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
    return {};
  }
  ComPtr<IWICStream> stream;
  if (FAILED(factory->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(bytes.data()),
                                          static_cast<DWORD>(bytes.size())))) {
    return {};
  }
  ComPtr<IWICBitmapDecoder> decoder;
  ComPtr<IWICBitmapFrameDecode> frame;
  ComPtr<IWICFormatConverter> converter;
  if (FAILED(factory->CreateDecoderFromStream(
          stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) ||
      FAILED(decoder->GetFrame(0, &frame)) ||
      FAILED(factory->CreateFormatConverter(&converter)) ||
      FAILED(converter->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA,
                                   WICBitmapDitherTypeNone, nullptr, 0.0,
                                   WICBitmapPaletteTypeCustom))) {
    return {};
  }
  UINT width = 0;
  UINT height = 0;
  // At most 2^28 pixels (a gigabyte of bitmap).
  if (FAILED(converter->GetSize(&width, &height)) || width == 0 ||
      height == 0 || static_cast<uint64_t>(width) * height > (1u << 28)) {
    return {};
  }
  const UINT stride = width * 4;
  const size_t size = static_cast<size_t>(stride) * height;
  std::vector<uint8_t> dib(sizeof(BITMAPINFOHEADER) + size);
  BITMAPINFOHEADER info = {};
  info.biSize = sizeof(info);
  info.biWidth = static_cast<LONG>(width);
  info.biHeight = static_cast<LONG>(height);  // bottom-up
  info.biPlanes = 1;
  info.biBitCount = 32;
  info.biCompression = BI_RGB;
  info.biSizeImage = static_cast<DWORD>(size);
  memcpy(dib.data(), &info, sizeof(info));
  uint8_t* pixels = dib.data() + sizeof(info);
  // The image's rows come top-down; the bitmap keeps them bottom-up.
  for (UINT y = 0; y < height; y++) {
    const WICRect row = {0, static_cast<INT>(y), static_cast<INT>(width), 1};
    if (FAILED(converter->CopyPixels(
            &row, stride, stride,
            pixels + static_cast<size_t>(height - 1 - y) * stride))) {
      return {};
    }
  }
  return dib;
}

// `bytes` on the open clipboard as `format`. False if they couldn't be.
bool SetData(UINT format, const std::vector<uint8_t>& bytes) {
  HGLOBAL handle = GlobalAlloc(GMEM_MOVEABLE, bytes.size());
  if (handle == nullptr) return false;
  void* data = GlobalLock(handle);
  if (data == nullptr) {
    GlobalFree(handle);
    return false;
  }
  memcpy(data, bytes.data(), bytes.size());
  GlobalUnlock(handle);
  // The clipboard owns it from here, unless it refuses it.
  if (SetClipboardData(format, handle) == nullptr) {
    GlobalFree(handle);
    return false;
  }
  return true;
}

}  // namespace

bool WriteClipboardImage(HWND owner, const std::vector<uint8_t>& bytes,
                         const std::string& type) {
  const std::vector<uint8_t> dib = DibOf(bytes);
  if (dib.empty()) return false;
  if (!OpenClipboard(owner)) return false;
  EmptyClipboard();
  bool copied = SetData(CF_DIB, dib);
  const UINT png = RegisterClipboardFormatW(L"PNG");
  if (type == "png" && png != 0 && SetData(png, bytes)) copied = true;
  CloseClipboard();
  return copied;
}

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
