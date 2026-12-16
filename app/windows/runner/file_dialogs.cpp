#include "file_dialogs.h"

#include <shobjidl.h>

namespace {

std::wstring Wide(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  int size = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                 static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring wide(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      wide.data(), size);
  return wide;
}

std::string Utf8(const wchar_t* wide) {
  int size = WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr,
                                 nullptr);
  if (size <= 1) return std::string();
  std::string utf8(size - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8.data(), size, nullptr,
                      nullptr);
  return utf8;
}

// Releases a COM object when it goes out of scope.
template <typename T>
class Ref {
 public:
  Ref() = default;
  Ref(const Ref&) = delete;
  Ref& operator=(const Ref&) = delete;
  ~Ref() {
    if (ptr_ != nullptr) ptr_->Release();
  }
  T* operator->() const { return ptr_; }
  T* get() const { return ptr_; }
  T** put() { return &ptr_; }

 private:
  T* ptr_ = nullptr;
};

// The file system path of `item`, empty if it has none.
std::string PathOf(IShellItem* item) {
  PWSTR path = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
    return std::string();
  }
  std::string utf8 = Utf8(path);
  CoTaskMemFree(path);
  return utf8;
}

}  // namespace

std::optional<std::vector<std::string>> ShowFileDialog(
    HWND owner, const FileDialogRequest& request) {
  Ref<IFileDialog> dialog;
  HRESULT hr = request.open
                   ? CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(dialog.put()))
                   : CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(dialog.put()));
  if (FAILED(hr)) return std::nullopt;

  FILEOPENDIALOGOPTIONS options = 0;
  dialog->GetOptions(&options);
  options |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR;
  options |= request.open ? FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST
                          : FOS_OVERWRITEPROMPT;
  dialog->SetOptions(options);

  const std::wstring title = Wide(request.title);
  if (!title.empty()) dialog->SetTitle(title.c_str());
  // One filter, "All files": no extension is added to a name typed
  // without one.
  const std::wstring all_files = Wide(request.all_files);
  const COMDLG_FILTERSPEC filter = {all_files.c_str(), L"*.*"};
  dialog->SetFileTypes(1, &filter);
  if (!request.folder.empty()) {
    Ref<IShellItem> folder;
    std::wstring path = Wide(request.folder);
    // "C:" alone is the current folder on C:, not its root.
    if (path.back() == L':') path += L'\\';
    if (SUCCEEDED(SHCreateItemFromParsingName(path.c_str(),
                                              nullptr,
                                              IID_PPV_ARGS(folder.put())))) {
      dialog->SetFolder(folder.get());
    }
  }
  const std::wstring name = Wide(request.name);
  if (!request.open && !name.empty()) dialog->SetFileName(name.c_str());

  hr = dialog->Show(owner);
  std::vector<std::string> paths;
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return paths;
  if (FAILED(hr)) return std::nullopt;

  if (request.open) {
    Ref<IFileOpenDialog> open;
    Ref<IShellItemArray> items;
    DWORD count = 0;
    if (FAILED(dialog->QueryInterface(IID_PPV_ARGS(open.put()))) ||
        FAILED(open->GetResults(items.put())) ||
        FAILED(items->GetCount(&count))) {
      return std::nullopt;
    }
    for (DWORD i = 0; i < count; i++) {
      Ref<IShellItem> item;
      if (FAILED(items->GetItemAt(i, item.put()))) continue;
      std::string path = PathOf(item.get());
      if (!path.empty()) paths.push_back(path);
    }
  } else {
    Ref<IShellItem> item;
    if (FAILED(dialog->GetResult(item.put()))) return std::nullopt;
    std::string path = PathOf(item.get());
    if (!path.empty()) paths.push_back(path);
  }
  return paths;
}
