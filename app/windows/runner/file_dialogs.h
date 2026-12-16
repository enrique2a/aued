#ifndef RUNNER_FILE_DIALOGS_H_
#define RUNNER_FILE_DIALOGS_H_

#include <windows.h>

#include <optional>
#include <string>
#include <vector>

// The texts and starting place of an Open or Save dialog, in UTF-8.
struct FileDialogRequest {
  bool open = true;       // false: Save as
  std::string folder;     // where it starts; empty: Windows decides
  std::string name;       // Save as: the name offered
  std::string title;      // the window's title
  std::string all_files;  // the name of the "*.*" filter
};

// Shows Explorer's Open dialog (several files) or Save dialog (which asks
// itself before replacing a file) over `owner` and waits for it. Returns
// the chosen paths in UTF-8, none if cancelled, nothing at all if the
// dialog could not be shown.
std::optional<std::vector<std::string>> ShowFileDialog(
    HWND owner, const FileDialogRequest& request);

#endif  // RUNNER_FILE_DIALOGS_H_
