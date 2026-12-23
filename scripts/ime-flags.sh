# Shared by the signed input method and its isolated integration tests.
ime_dist="$PWD/.build/ime/prepared/dist"
ime_flags=(-target "$(uname -m)-apple-macos13.0" -swift-version 5
    -import-objc-header Sources/TactoraIME/Rime/Bridge.h -I "$ime_dist/include"
    -L "$ime_dist/lib" -lrime
    -Xlinker -needed_library -Xlinker "$ime_dist/lib/rime-plugins/librime-octagram.dylib"
    -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
ime_sources=(Sources/ToolCore/IME{Preferences,Model,Artwork,CandidateView,Options,History}.swift
    Sources/ToolCore/{BoundedFileReader,QuickCalculator,QuickCurrency,QuickActionHighlightIndex,FileSearch}.swift
    Sources/WallpaperApp/QuickInputActions.swift Sources/TactoraIME/{Rime,AI}/*.swift)
for file in Sources/TactoraIME/Frontend/*.swift; do
    [[ "$file" == */main.swift ]] || ime_sources+=("$file")
done
