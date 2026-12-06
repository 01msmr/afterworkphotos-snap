<?php
// snap.afterworkphotos.com/upload.php — receives one square JPEG from the
// afterworksnap app and PUTs it into afterworkphotos/inbox/ through the
// GitHub contents API. The ingest workflow does the rest. Nothing else:
// no listing, no delete.
//
// POST, Authorization: Bearer <app secret>, Content-Type: image/jpeg,
// X-Filename: yyyyMMdd-HHmmss.jpg, the JPEG as the body.
// 201 created · 200 already there · 400 bad body or name · 401 wrong secret
// 405 not POST or not HTTPS · 413 over 12 MB · 502 GitHub failed

require __DIR__ . '/snap-secret.php';

const MAX_BYTES = 12 * 1024 * 1024;
const REPO      = '01msmr/afterworkphotos';
const BRANCH    = 'main';

const NEXT_NAME = __DIR__ . '/snap-next-name.txt';   // optional, one line, never in git: see below
const HEAD_BYTES = 131072;

header('Content-Type: text/plain; charset=utf-8');
function answer(int $code, string $text): never { http_response_code($code); echo $text, "\n"; exit; }

/**
 * The JPEG with its EXIF ImageDescription (the name the ingest reads) set to
 * $text, or null if that can't be done (no EXIF, no ImageDescription entry, not
 * inside $jpeg, would overflow the APP1 segment). The new string is appended to
 * the TIFF block, so every other offset stays valid.
 */
function with_description(string $jpeg, string $text): ?string {
    if (substr($jpeg, 0, 2) !== "\xFF\xD8") return null;
    $pos = 2;
    while ($pos + 4 <= strlen($jpeg) && $jpeg[$pos] === "\xFF") {
        $marker = ord($jpeg[$pos + 1]);
        if ($marker === 0xDA) return null;                       // image data: no EXIF before it
        $len = unpack('n', substr($jpeg, $pos + 2, 2))[1];
        if ($pos + 2 + $len > strlen($jpeg)) return null;
        if ($marker === 0xE1 && substr($jpeg, $pos + 4, 6) === "Exif\0\0") break;
        $pos += 2 + $len;
    }
    if ($pos + 10 > strlen($jpeg) || ord($jpeg[$pos + 1]) !== 0xE1) return null;
    $tiff = substr($jpeg, $pos + 10, $len - 8);
    $le = substr($tiff, 0, 2) === 'II';
    if (!$le && substr($tiff, 0, 2) !== 'MM') return null;
    $u16 = fn(int $o) => strlen($tiff) >= $o + 2 ? unpack($le ? 'v' : 'n', substr($tiff, $o, 2))[1] : null;
    $u32 = fn(int $o) => strlen($tiff) >= $o + 4 ? unpack($le ? 'V' : 'N', substr($tiff, $o, 4))[1] : null;
    $ifd = $u32(4);
    $n   = $ifd === null ? null : $u16($ifd);
    if ($n === null) return null;
    for ($i = 0; $i < $n; $i++) {
        $e = $ifd + 2 + 12 * $i;
        if ($u16($e) !== 0x010E) continue;
        $value = $text . "\0";
        $count = strlen($value);
        if ($count <= 4) {
            $field = str_pad($value, 4, "\0");
        } else {
            if (strlen($tiff) % 2) $tiff .= "\0";
            $field = pack($le ? 'V' : 'N', strlen($tiff));
            $tiff .= $value;
        }
        $tiff = substr($tiff, 0, $e + 2) . pack($le ? 'v' : 'n', 2) . pack($le ? 'V' : 'N', $count)
              . $field . substr($tiff, $e + 12);
        if (strlen($tiff) + 8 > 65535) return null;
        return substr($jpeg, 0, $pos) . "\xFF\xE1" . pack('n', strlen($tiff) + 8) . "Exif\0\0" . $tiff
             . substr($jpeg, $pos + 2 + $len);
    }
    return null;
}

$https = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off')
      || (($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https');
if (!$https || ($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') answer(405, 'POST over HTTPS only');

$auth = $_SERVER['HTTP_AUTHORIZATION'] ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION'] ?? '';
$given = preg_match('/^Bearer\s+(\S+)$/', $auth, $m) ? $m[1] : '';
if (!hash_equals(UPLOAD_SECRET, $given)) answer(401, 'wrong secret');

$name = $_SERVER['HTTP_X_FILENAME'] ?? '';
if (!preg_match('/^\d{8}-\d{6}\.jpg$/', $name)) answer(400, 'bad filename');

$len = (int)($_SERVER['CONTENT_LENGTH'] ?? 0);
if ($len > MAX_BYTES) answer(413, 'over 12 MB');

// Stream the body: php://input -> base64 -> JSON in a temp file -> curl.
// Peak memory stays at a few chunks however big the photo is (the old
// file_get_contents + base64_encode + json_encode held it three times over).
$in  = fopen('php://input', 'rb');
$tmp = tmpfile();
fwrite($tmp, '{"message":' . json_encode("photo $name") . ',"branch":' . json_encode(BRANCH) . ',"content":"');
$enc  = stream_filter_append($tmp, 'convert.base64-encode', STREAM_FILTER_WRITE);

// The first HEAD_BYTES are read together: they hold the EXIF block, which a
// pending one-time name (snap-next-name.txt) may rewrite.
$head = '';
while (strlen($head) < HEAD_BYTES && !feof($in)) {
    $part = fread($in, HEAD_BYTES - strlen($head));
    if ($part === false || $part === '') break;
    $head .= $part;
}
if (substr($head, 0, 3) !== "\xFF\xD8\xFF") answer(400, 'not a JPEG');
$size = strlen($head);
if ($size > MAX_BYTES) answer(413, 'over 12 MB');

// One-time name: the first line of snap-next-name.txt, if the file exists,
// goes into the next upload's ImageDescription; the file is deleted once that
// upload has reached GitHub. Create it on the server by hand; it is not in git.
$nextName = null;
if (is_readable(NEXT_NAME)) {
    $line = trim((string)strtok((string)file_get_contents(NEXT_NAME), "\r\n"));
    $line = preg_replace('/[\x00-\x1F\x7F]/', '', $line);
    if ($line !== '' && strlen($line) <= 120) {
        $stamped = with_description($head, $line);
        if ($stamped !== null) { $head = $stamped; $nextName = $line; }
    }
}
fwrite($tmp, $head);
while (!feof($in)) {
    $chunk = fread($in, 65536);
    if ($chunk === false || $chunk === '') break;
    $size += strlen($chunk);
    if ($size > MAX_BYTES) answer(413, 'over 12 MB');
    fwrite($tmp, $chunk);
}
fclose($in);
if ($size < 100) answer(400, 'not a JPEG');
stream_filter_remove($enc);                 // flushes the base64 padding
fwrite($tmp, '"}');
$total = fstat($tmp)['size'];
rewind($tmp);

$ch = curl_init('https://api.github.com/repos/' . REPO . '/contents/inbox/' . $name);
curl_setopt_array($ch, [
    CURLOPT_UPLOAD         => true,         // PUT, body from CURLOPT_INFILE
    CURLOPT_INFILE         => $tmp,
    CURLOPT_INFILESIZE     => $total,
    CURLOPT_RETURNTRANSFER => true,
    CURLOPT_TIMEOUT        => 60,
    CURLOPT_HTTPHEADER     => [
        'Authorization: Bearer ' . GITHUB_TOKEN,
        'Accept: application/vnd.github+json',
        'X-GitHub-Api-Version: 2022-11-28',
        'User-Agent: afterworksnap-upload/1.0',
        'Content-Type: application/json',
        'Expect:',
    ],
]);
$body = curl_exec($ch);
$code = curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
curl_close($ch);
fclose($tmp);

if ($nextName !== null && ($code === 201 || $code === 422)) @unlink(NEXT_NAME);   // used once, whatever the answer
if ($code === 201) answer(201, "created inbox/$name");
if ($code === 422) answer(200, "already there: inbox/$name");   // path exists, no sha given
answer(502, "GitHub answered $code");
