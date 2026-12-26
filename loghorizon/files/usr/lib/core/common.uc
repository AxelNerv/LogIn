#!/usr/bin/env ucode

let fs = require("fs");

function as_string(value) {
    return value == null ? "" : "" + value;
}

function read_json_file(path) {
    let data = fs.readfile(path);
    if (data == null)
        return null;

    try {
        return json(data);
    }
    catch (e) {
        return null;
    }
}

function read_stdin() {
    let input = fs.open("/dev/stdin", "r");
    if (!input)
        return "";
    let data = input.read("all");
    input.close();
    return data == null ? "" : data;
}

function read_stdin_json() {
    let data = read_stdin();
    try {
        return json(data);
    }
    catch (e) {
        return null;
    }
}

function write_json(value) {
    print(sprintf("%J", value), "\n");
}

function write_compact_string_array(values) {
    print("[");
    for (let i = 0; i < length(values); i++) {
        if (i > 0)
            print(",");
        print(sprintf("%J", as_string(values[i])));
    }
    print("]\n");
}

function csv_to_json_array(value) {
    value = as_string(value);
    write_compact_string_array(value == "" ? [] : split(value, ","));
}

function write_json_file(path, value) {
    return fs.writefile(path, sprintf("%J\n", value));
}

function is_flash_path(path) {
    path = as_string(path);
    if (path == "" || substr(path, 0, 5) == "/tmp/" || substr(path, 0, 9) == "/var/run/" ||
        substr(path, 0, 5) == "/run/" || substr(path, 0, 9) == "/dev/shm/")
        return false;
    return true;
}

// Byte-for-byte comparison before writing protects router NAND flash from
// redundant erase/write cycles when generated configs or rule sets are unchanged.
function write_file_if_changed(path, content) {
    path = as_string(path);
    content = as_string(content);
    let existing = fs.readfile(path);
    if (existing != null && existing == content)
        return { ok: true, written: false };

    let tmp = path + ".tmp." + sprintf("%d", time());
    let written = fs.writefile(tmp, content);
    if (written == null || (type(written) == "boolean" && !written)) {
        try { fs.unlink(tmp); } catch (e) {}
        return { ok: false, written: false };
    }
    if (!fs.rename(tmp, path)) {
        try { fs.unlink(tmp); } catch (e) {}
        return { ok: false, written: false };
    }
    return { ok: true, written: true };
}

function write_json_file_if_changed(path, value) {
    return write_file_if_changed(path, sprintf("%J\n", value));
}

function strip_internal_fields(value) {
    if (type(value) == "array") {
        for (let i = 0; i < length(value); i++)
            value[i] = strip_internal_fields(value[i]);
        return value;
    }

    if (type(value) == "object") {
        for (let key in keys(value)) {
            if (substr(key, 0, 2) == "__") {
                delete value[key];
                continue;
            }
            value[key] = strip_internal_fields(value[key]);
        }
    }

    return value;
}

function array_or_empty(value) {
    return type(value) == "array" ? value : [];
}

function object_or_empty(value) {
    return type(value) == "object" ? value : {};
}

function object_key_count(value) {
    return type(value) == "object" ? length(keys(value)) : 0;
}

function option(section, key, fallback) {
    if (fallback == null)
        fallback = "";
    let value = object_or_empty(section)[key];
    if (value == null)
        return fallback;
    if (type(value) == "array")
        return join(" ", value);
    return as_string(value);
}

function list_option(section, key) {
    let value = object_or_empty(section)[key];
    if (value == null)
        return [];
    if (type(value) == "array")
        return value;
    let text = trim(as_string(value));
    return text == "" ? [] : split(text, " ");
}

function bool_option(section, key, fallback) {
    if (fallback == null)
        fallback = false;
    let value = option(section, key, fallback ? "1" : "0");
    return value == "1" || value == "true" || value == "yes" || value == "on";
}

function int_option(section, key, fallback) {
    let value = option(section, key, fallback);
    if (match(value, /[^0-9]/))
        return int(fallback, 10);
    return int(value, 10);
}

const MD5_S = [
    7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
    5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
    4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
    6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];

const MD5_K = [
    0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
    0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
    0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
    0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
    0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
    0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
    0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
    0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
    0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
    0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
    0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
    0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
    0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
    0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
    0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
    0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
];

function md5_word_le_hex(word) {
    word = word & 0xffffffff;
    return sprintf("%02x%02x%02x%02x",
        word & 0xff,
        (word >> 8) & 0xff,
        (word >> 16) & 0xff,
        (word >> 24) & 0xff
    );
}

function md5_hex(value) {
    let data = as_string(value);
    let orig_len = length(data);
    let bytes = [];
    for (let i = 0; i < orig_len; i++)
        push(bytes, ord(data, i));

    push(bytes, 0x80);
    while ((length(bytes) % 64) != 56)
        push(bytes, 0);

    let bit_len = orig_len * 8;
    let bit_lo = bit_len & 0xffffffff;
    let bit_hi = (bit_len >> 32) & 0xffffffff;
    for (let shift = 0; shift < 32; shift += 8)
        push(bytes, (bit_lo >> shift) & 0xff);
    for (let shift = 0; shift < 32; shift += 8)
        push(bytes, (bit_hi >> shift) & 0xff);

    let a0 = 0x67452301;
    let b0 = 0xefcdab89;
    let c0 = 0x98badcfe;
    let d0 = 0x10325476;
    let total = length(bytes);
    let M = [];

    for (let offset = 0; offset < total; offset += 64) {
        for (let j = 0; j < 16; j++) {
            let p = offset + j * 4;
            M[j] = bytes[p] | (bytes[p + 1] << 8) | (bytes[p + 2] << 16) | (bytes[p + 3] << 24);
        }

        let A = a0;
        let B = b0;
        let C = c0;
        let D = d0;

        for (let i = 0; i < 64; i++) {
            let F, g;
            if (i < 16) {
                F = ((B & C) | ((~B & 0xffffffff) & D)) & 0xffffffff;
                g = i;
            }
            else if (i < 32) {
                F = ((D & B) | ((~D & 0xffffffff) & C)) & 0xffffffff;
                g = (5 * i + 1) % 16;
            }
            else if (i < 48) {
                F = (B ^ C ^ D) & 0xffffffff;
                g = (3 * i + 5) % 16;
            }
            else {
                F = (C ^ (B | (~D & 0xffffffff))) & 0xffffffff;
                g = (7 * i) % 16;
            }

            let sum = (F + A + MD5_K[i] + M[g]) & 0xffffffff;
            let shift = MD5_S[i];
            let rotated = ((sum << shift) | (sum >> (32 - shift))) & 0xffffffff;
            A = D;
            D = C;
            C = B;
            B = (B + rotated) & 0xffffffff;
        }

        a0 = (a0 + A) & 0xffffffff;
        b0 = (b0 + B) & 0xffffffff;
        c0 = (c0 + C) & 0xffffffff;
        d0 = (d0 + D) & 0xffffffff;
    }

    return md5_word_le_hex(a0) + md5_word_le_hex(b0) + md5_word_le_hex(c0) + md5_word_le_hex(d0);
}

return {
    as_string,
    read_json_file,
    read_stdin,
    read_stdin_json,
    write_json,
    write_compact_string_array,
    csv_to_json_array,
    write_json_file,
    is_flash_path,
    write_file_if_changed,
    write_json_file_if_changed,
    strip_internal_fields,
    array_or_empty,
    object_or_empty,
    object_key_count,
    option,
    list_option,
    bool_option,
    int_option,
    md5_hex
};
