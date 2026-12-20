// Private, device-local snapshots. Never parse caller supplied paths as shell
// commands. The generated sing-box file can be large, so stream it via cp.
let fs = require("fs");
let constants = require("core.constants");

function quote(s) {
    return "'" + replace(s, /'/g, "'\\''") + "'";
}

function output(command) {
    let pipe = fs.popen(command + " 2>/dev/null", "r");
    if (!pipe)
        return null;
    let data = pipe.read("all");
    return pipe.close() == 0 ? data : null;
}

function private_dir(path) {
    let st = fs.lstat(path);
    if (!st)
        return fs.mkdir(path, 0700);
    return st.type == "directory" && st.uid == fs.stat("/proc/self").uid &&
        (st.mode & 0077) == 0;
}

// Same-filesystem publication. Check short writes and delayed ENOSPC before
// rename, including when overwriting a previously valid recovery record.
function write_atomic(path, data) {
    let tmp = path + ".tmp." + fs.readlink("/proc/self");
    let file = fs.open(tmp, "wx", 0600);
    if (!file)
        return false;
    let ok = file.write(data) == length(data);
    ok = file.close() && ok;
    if (ok && fs.readfile(tmp) === data && fs.rename(tmp, path))
        return true;
    fs.unlink(tmp);
    return false;
}

function free_kb(path) {
    let data = output("df -Pk " + quote(path));
    if (!data)
        return 0;
    let fields = split(trim(split(trim(data), "\n")[-1]), /[ \t]+/);
    return length(fields) >= 6 ? int(fields[3]) : 0;
}

function has_space(dir, paths, reserve) {
    let args = [];
    for (let path in paths)
        if (fs.lstat(path))
            push(args, quote(path));

    if (length(args)) {
        let data = output("du -sk " + join(" ", args));
        if (!data)
            return false;
        for (let line in split(trim(data), "\n")) {
            let size = match(line, /^([0-9]+)[ \t]/);
            if (!size)
                return false;
            reserve += int(size[1]);
        }
    }
    return free_kb(dir) >= reserve;
}

function snapshot_table(dir, live) {
    let table = constants.NFT_TABLE_NAME;
    if (!match(table, /^[a-zA-Z0-9_]+$/))
        return false;
    let tables = output("nft list tables");
    if (tables == null)
        return false;
    let exists = index(split(tables, "\n"), "table inet " + table) >= 0;
    if (live && !exists)
        return false;

    // "add" is idempotent. One nft batch also works when a failed rebuild
    // has already removed the table. Leave every unrelated table alone.
    let path = dir + "/restore.nft";
    if (!write_atomic(path, "add table inet " + table + "\ndelete table inet " + table + "\n"))
        return false;
    let size = fs.stat(path).size;
    if (exists && (system("nft -n list table inet " + table + " >>" + quote(path) + " 2>/dev/null") != 0 ||
        fs.stat(path).size <= size))
        return false;
    return system("nft -c -f " + quote(path) + " >/dev/null 2>&1") == 0;
}

function absolute(path) {
    return type(path) == "string" && match(path, /^\/[^\/]/) &&
        !match(path, /\/\.\.?(\/|$)|[\r\n]|\/$/);
}

function capture(dir, tx, files, dirs) {
    tx.files = [];
    let seen = {};
    for (let path in [ ...files, ...dirs ]) {
        if (!absolute(path))
            return "invalid_path";
        if (seen[path])
            continue;
        seen[path] = true;
        let st = fs.lstat(path);
        let tree = index(dirs, path) >= 0;
        if (st && st.type != (tree ? "directory" : "file"))
            return "invalid_path";
        push(tx.files, { path, tree, present: !!st });
    }

    // Allow room for staging restored lists, metadata and the nft dump.
    if (!has_space(dir, keys(seen), 512))
        return "no_space";
    if (!snapshot_table(dir, tx.live))
        return "firewall_backup_failed";
    for (let i, item in tx.files) {
        if (!item.present)
            continue;
        let backup = dir + "/" + i;
        if (system("cp -a " + quote(item.path) + " " + quote(backup) + " 2>/dev/null") != 0 ||
            !fs.lstat(backup) || (!item.tree && fs.stat(item.path).size != fs.stat(backup).size))
            return "backup_failed";
    }
    if (!has_space(dir, dirs, 256))
        return "no_space";
    return "";
}

// uci.commit may have changed the generated file's destination since arm.
function extend(dir, tx, path) {
    if (!absolute(path))
        return false;
    for (let item in tx.files)
        if (item.path == path)
            return !item.tree;
    let st = fs.lstat(path);
    let dest = dir + "/" + length(tx.files);
    if (st && (st.type != "file" || !has_space(dir, [ path ], 256) ||
        system([ "cp", "-a", path, dest ]) || fs.stat(dest).size != st.size))
        return false;
    push(tx.files, { path, tree: false, present: !!st });
    return true;
}

function discard(path) {
    return system([ "rm", "-rf", path ]) == 0;
}

function restore_item(item, source, id) {
    let path = item.path;
    let st = fs.lstat(path);
    if (st && st.type != (item.tree ? "directory" : "file"))
        return false;
    if (!item.present)
        return !st || (item.tree ? discard(path) : fs.unlink(path));

    if (!fs.lstat(source))
        return false;
    let stage = path + ".restore." + id;
    let old = path + ".replaced." + id;
    if (fs.lstat(stage) || fs.lstat(old))
        return false;
    if (system("cp -a " + quote(source) + " " + quote(stage) + " 2>/dev/null") != 0) {
        discard(stage);
        return false;
    }

    let swap = st && item.tree;
    if (swap && !fs.rename(path, old)) {
        discard(stage);
        return false;
    }
    if (!fs.rename(stage, path)) {
        if (swap)
            fs.rename(old, path);
        discard(stage);
        return false;
    }
    return !swap || discard(old);
}

function restore_files(dir, tx, skip) {
    let ok = true;
    for (let i, item in tx.files)
        if (index(skip, item.path) < 0 && !restore_item(item, dir + "/" + i, tx.id))
            ok = false;
    return ok;
}

function restore_table(dir) {
    return system("nft -f " + quote(dir + "/restore.nft") + " >/dev/null 2>&1") == 0;
}

return { private_dir, write_atomic, capture, extend, restore_files, restore_table, discard, has_space };
