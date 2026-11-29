return {
    cmd = { "yaml-language-server", "--stdio" },
    filetypes = { "yaml" },
    root_markers = { ".git"},
    settings = {
        redhat = { telemetry = { enable = false } },
        -- Enable fromatting (default = disable)
        yaml = { format = { enable = true} },
    }
}
