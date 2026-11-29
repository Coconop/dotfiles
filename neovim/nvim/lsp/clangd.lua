return {
    cmd = {
        "clangd",
        "--background-index",
        "--background-index-priority=low",
        "-j=4",
        "--clang-tidy",
        "--header-insertion=iwyu",
        "--all-scopes-completion",
        "--completion-style=detailed",
        "--function-arg-placeholders",
        "--fallback-style=llvm",
    },

    filetypes = { "c", "cpp", "objc", "objcpp", "cuda", "proto" },

    root_markers = {"compile_commands.json", "compile_flags.txt", ".git"},
}
