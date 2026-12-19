#!/usr/bin/env ucode

let fs = require("fs");
let nfq = require("providers.nfqueue.validator");
let byedpi = require("providers.byedpi.validator");
let catalog = json(fs.readfile(ARGV[0]));

if (catalog.schema_version != 1 || type(catalog.presets) != "array" || length(catalog.presets) != 9)
    die("catalog is incomplete\n");

let ids = {};
let zapret = 0;
let zapret2 = 0;
let byedpi_count = 0;
for (let preset in catalog.presets) {
    if (type(preset) != "object" || preset.id == "" || preset.label == "" || preset.strategy == "")
        die("preset fields are incomplete\n");
    if (ids[preset.id]) die("duplicate preset id: " + preset.id + "\n");
    ids[preset.id] = true;
    let result;
    if (preset.engine == "zapret") {
        zapret++;
        result = nfq.validate_strategy("nfqws", preset.strategy, "");
    } else if (preset.engine == "zapret2") {
        zapret2++;
        result = nfq.validate_strategy("nfqws2", preset.strategy, "");
    } else if (preset.engine == "byedpi") {
        byedpi_count++;
        result = byedpi.validate_byedpi_strategy(preset.strategy);
    } else {
        die("unsupported preset engine: " + preset.engine + "\n");
    }
    if (!result.valid) die("invalid preset " + preset.id + ": " + result.message + "\n");
}
if (zapret != 3 || zapret2 != 3 || byedpi_count != 3 ||
    !ids["login-youtube-mgts"] || !ids["login-discord-mgts"] || !ids["login-telegram-mgts"] ||
    !ids["login-youtube-zapret2"] || !ids["login-discord-zapret2"] || !ids["login-telegram-zapret2"] ||
    !ids["login-youtube-byedpi"] || !ids["login-discord-byedpi"] || !ids["login-telegram-byedpi"])
    die("expected YouTube, Discord and Telegram presets for zapret, zapret2 and byedpi\n");
print("DPI preset catalog checks passed\n");
