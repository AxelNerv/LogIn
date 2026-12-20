// Only inspect the certificate envelope and the leaf constraints here.
// curl's TLS backend performs certificate and peer verification.
function take_der(input, tag) {
    let pos = input.pos;
    let data = input.data;
    if (ord(data, pos++) !== tag || pos >= length(data))
        die("Invalid DER");

    let size = ord(data, pos++);
    if (size >= 128) {
        let count = size - 128;
        if (count < 1 || count > 2 || pos + count > length(data) || ord(data, pos) == 0)
            die("Invalid DER length");
        size = ord(data, pos++);
        if (count == 2)
            size = size * 256 + ord(data, pos++);
        if (size < 128)
            die("Non-canonical DER length");
    }

    if (pos + size > length(data))
        die("Truncated DER");
    input.pos = pos + size;
    return substr(data, pos, size);
}

function sequence(data) {
    let input = { data, pos: 0 };
    let body = take_der(input, 0x30);
    if (input.pos != length(data))
        die("Trailing DER data");
    return { data: body, pos: 0 };
}

function leaf_for_ip(der, ip) {
    let cert = sequence(der);
    let tbs = { data: take_der(cert, 0x30), pos: 0 };
    let algorithm = take_der(cert, 0x30);
    let signature = take_der(cert, 0x03);
    if (cert.pos != length(cert.data) || length(signature) < 2 || ord(signature) != 0)
        return false;

    if (take_der(tbs, 0xa0) !== "\x02\x01\x02") // v3
        return false;
    take_der(tbs, 0x02); // serial
    if (take_der(tbs, 0x30) !== algorithm)
        return false;
    let issuer = take_der(tbs, 0x30);
    take_der(tbs, 0x30); // validity
    if (take_der(tbs, 0x30) !== issuer)
        return false;
    take_der(tbs, 0x30); // subjectPublicKeyInfo
    let extensions = sequence(take_der(tbs, 0xa3));
    let found = false;
    while (extensions.pos < length(extensions.data)) {
        let ext = { data: take_der(extensions, 0x30), pos: 0 };
        let oid = take_der(ext, 0x06);
        if (ord(ext.data, ext.pos) == 0x01)
            take_der(ext, 0x01); // critical
        let value = take_der(ext, 0x04);
        if (ext.pos != length(ext.data))
            return false;
        // basicConstraints for a leaf is an empty sequence (cA defaults to false).
        if (oid === "\x55\x1d\x13" && value !== "\x30\x00")
            return false;
        if (oid === "\x55\x1d\x11") {
            let names = sequence(value);
            while (names.pos < length(names.data)) {
                let tag = ord(names.data, names.pos);
                let name = take_der(names, tag);
                if (tag == 0x87 && name === ip)
                    found = true;
            }
        }
    }
    return found && tbs.pos == length(tbs.data);
}

// null means a normal subscription. A malformed pin must never become one.
function parse(entry) {
    if (index(entry, "\x00") >= 0)
        return false;
    if (!match(entry, /([?#&]|%23)login[-_]cert/i) &&
        !match(entry, /^https?:\/\/[0-9.]+:[0-9]+\/[A-Za-z0-9_-]{10,}\/[A-Za-z0-9_-]{10,}#/i))
        return null;

    if (length(entry) > 16384)
        return false;
    let m = match(entry, /^(https:\/\/([0-9.]+):([1-9][0-9]{3,4})\/[A-Za-z0-9_-]{10,}\/[A-Za-z0-9_-]{10,})#login-cert=([A-Za-z0-9_-]+)$/);
    if (!m || m[0] !== entry || int(m[3]) < 1024 || int(m[3]) > 65535)
        return false;

    let ip = iptoarr(m[2]);
    if (length(ip) != 4 || join(".", ip) !== m[2])
        return false;

    let encoded = replace(replace(m[4], /-/g, "+"), /_/g, "/");
    while (length(encoded) % 4)
        encoded += "=";
    let der = b64dec(encoded);
    if (!der || b64enc(der) !== encoded)
        return false;
    try {
        if (!leaf_for_ip(der, chr(ip[0], ip[1], ip[2], ip[3])))
            return false;
    }
    catch (e) {
        return false;
    }

    let pem = "-----BEGIN CERTIFICATE-----\n";
    for (let i = 0; i < length(encoded); i += 64)
        pem += substr(encoded, i, 64) + "\n";
    return { url: m[1], pem: pem + "-----END CERTIFICATE-----\n" };
}

return { parse };
