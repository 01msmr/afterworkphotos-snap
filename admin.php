<?php
// snap.afterworkphotos.com/admin.php — edit the landing page's texts in the
// page's own layout. Saves snap-content.json next to index.html, which index.html
// reads on load; deleting that file (the "defaults" button) restores the page
// as written in index.html. Nothing else: no uploads, no other files.
//
// Login: one password, its hash in snap-admin.php (see snap-admin.example.php).
// HTTPS only · session cookie HttpOnly + SameSite=Strict · CSRF token on every
// write · 5 wrong passwords per IP per 15 minutes, then a wait.

require __DIR__ . '/snap-admin.php';

const CONTENT  = __DIR__ . '/snap-content.json';
const ATTEMPTS = __DIR__ . '/snap-admin-attempts.json';
const PAGE     = __DIR__ . '/index.html';
// key => max length; p* take a little HTML (i, b, a with an https href), the rest is plain text
const FIELDS   = ['title' => 200, 'h1a' => 60, 'h1b' => 60, 'h1c' => 60, 'alt' => 400, 'p1' => 3000, 'p2' => 3000, 'p3' => 3000];

$https = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off')
      || (($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https');
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('X-Frame-Options: DENY');
header('X-Content-Type-Options: nosniff');
header("Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'");
if (!$https) { http_response_code(405); exit('HTTPS only'); }

session_name('snapadmin');
session_set_cookie_params(['path' => '/', 'secure' => true, 'httponly' => true, 'samesite' => 'Strict']);
session_start();

function e(string $s): string { return htmlspecialchars($s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }

/** The page's own texts, as index.html has them: the defaults. */
function defaults(): array {
    $dom = new DOMDocument();
    @$dom->loadHTML('<?xml encoding="utf-8"?>' . (string)file_get_contents(PAGE));
    $out = [];
    foreach ((new DOMXPath($dom))->query('//*[@data-k]') as $n) {
        $k = $n->getAttribute('data-k');
        if (!isset(FIELDS[$k])) continue;
        if ($k === 'alt') { $out[$k] = $n->getAttribute('alt'); continue; }
        $html = '';
        foreach ($n->childNodes as $c) $html .= $dom->saveHTML($c);
        $html = trim(preg_replace('/\s+/', ' ', $html));
        $out[$k] = $k[0] === 'p' ? $html : html_entity_decode(strip_tags($html), ENT_QUOTES, 'UTF-8');
    }
    return $out;
}

/** i, b and a[href=https://…] survive, with nothing else on them; other tags are dropped, their text kept. */
function clean_html(string $html): string {
    $dom = new DOMDocument();
    @$dom->loadHTML('<?xml encoding="utf-8"?><div id="r">' . $html . '</div>', LIBXML_HTML_NOIMPLIED | LIBXML_HTML_NODEFDTD);
    $root = $dom->getElementById('r') ?? $dom->documentElement;
    $walk = function (DOMNode $parent) use (&$walk, $dom): void {
        foreach (iterator_to_array($parent->childNodes) as $n) {
            if ($n->nodeType !== XML_ELEMENT_NODE) { if ($n->nodeType !== XML_TEXT_NODE) $parent->removeChild($n); continue; }
            $walk($n);
            $tag = strtolower($n->nodeName);
            if (in_array($tag, ['script', 'style', 'iframe', 'object', 'embed', 'template', 'svg', 'math'], true)) { $parent->removeChild($n); continue; }
            $keep = ['i' => 'i', 'em' => 'i', 'b' => 'b', 'strong' => 'b'];
            if ($tag === 'a') {
                $href = trim($n->getAttribute('href'));
                if (preg_match('~^https://[^\s"<>]+$~i', $href)) {
                    foreach (iterator_to_array($n->attributes) as $a) $n->removeAttribute($a->name);
                    $n->setAttribute('href', $href);
                    continue;
                }
            } elseif (isset($keep[$tag])) {
                foreach (iterator_to_array($n->attributes) as $a) $n->removeAttribute($a->name);
                if ($keep[$tag] !== $tag) {   // em/strong -> i/b
                    $new = $dom->createElement($keep[$tag]);
                    while ($n->firstChild) $new->appendChild($n->firstChild);
                    $parent->replaceChild($new, $n);
                }
                continue;
            }
            while ($n->firstChild) $parent->insertBefore($n->firstChild, $n);   // unwrap
            $parent->removeChild($n);
        }
    };
    $walk($root);
    $out = '';
    foreach ($root->childNodes as $c) $out .= $dom->saveHTML($c);
    return trim($out);
}

function current_values(): array {
    $v = defaults();
    $saved = is_file(CONTENT) ? json_decode((string)file_get_contents(CONTENT), true) : null;
    if (is_array($saved)) foreach (FIELDS as $k => $_) if (isset($saved[$k]) && is_string($saved[$k])) $v[$k] = $saved[$k];
    return $v;
}

function throttled(string $ip): bool {
    $all = is_file(ATTEMPTS) ? (json_decode((string)file_get_contents(ATTEMPTS), true) ?: []) : [];
    $recent = array_filter($all[$ip] ?? [], fn($t) => $t > time() - 900);
    return count($recent) >= 5;
}
function note_attempt(string $ip, bool $ok): void {
    $all = is_file(ATTEMPTS) ? (json_decode((string)file_get_contents(ATTEMPTS), true) ?: []) : [];
    foreach ($all as $k => $list) { $all[$k] = array_values(array_filter($list, fn($t) => $t > time() - 900)); if (!$all[$k]) unset($all[$k]); }
    if ($ok) unset($all[$ip]); else $all[$ip][] = time();
    @file_put_contents(ATTEMPTS, json_encode($all), LOCK_EX);
}

$ip      = $_SERVER['REMOTE_ADDR'] ?? '?';
$method  = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$action  = $method === 'POST' ? (string)($_POST['action'] ?? '') : '';
$message = '';

if ($action === 'login') {
    if (throttled($ip)) { http_response_code(429); $message = 'Too many tries. Wait a quarter of an hour.'; }
    elseif (password_verify((string)($_POST['password'] ?? ''), ADMIN_HASH)) {
        note_attempt($ip, true);
        session_regenerate_id(true);
        $_SESSION['ok'] = true;
        $_SESSION['csrf'] = bin2hex(random_bytes(16));
        header('Location: admin.php'); exit;
    } else { note_attempt($ip, false); usleep(500000); http_response_code(401); $message = 'Wrong password.'; }
}

$in = !empty($_SESSION['ok']);
if ($in && in_array($action, ['save', 'reset', 'logout'], true)) {
    if (!hash_equals($_SESSION['csrf'] ?? '', (string)($_POST['csrf'] ?? ''))) { http_response_code(403); exit('bad token'); }
    if ($action === 'logout') { $_SESSION = []; session_destroy(); header('Location: admin.php'); exit; }
    if ($action === 'reset') {
        if (is_file(CONTENT) && !@unlink(CONTENT)) { http_response_code(500); $message = 'Could not delete snap-content.json.'; }
        else $message = 'Defaults restored.';
    } else {
        $new = [];
        foreach (FIELDS as $k => $max) {
            $val = trim(str_replace("\r", '', (string)($_POST[$k] ?? '')));
            $val = mb_substr($val, 0, $max);
            $new[$k] = $k[0] === 'p' ? clean_html($val) : trim(preg_replace('/[\x00-\x1F\x7F]/u', ' ', $val));
        }
        $tmp = CONTENT . '.tmp';
        if (@file_put_contents($tmp, json_encode($new, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT), LOCK_EX) === false || !@rename($tmp, CONTENT)) {
            http_response_code(500); $message = 'Could not write snap-content.json — is the folder writable for PHP?';
        } else $message = 'Saved. The page shows it at once.';
    }
}

// the page's own style, so the editor looks like the page
$page = (string)file_get_contents(PAGE);
$style = preg_match('~<style>(.*?)</style>~s', $page, $m) ? $m[1] : '';
?>
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>admin · snap.afterworkphotos.com</title>
<meta name="color-scheme" content="dark light">
<style>
<?= $style ?>
  /* the editor */
  input[type=text], input[type=password], textarea { font: inherit; color: inherit; background: transparent; border: 1px dashed var(--line);
    border-radius: 3px; padding: 2px 5px; box-sizing: border-box; }
  input:focus, textarea:focus { outline: 1px solid var(--accent); }
  h1 input { font-weight: bold; text-align: center; width: 100%; min-width: 0; }
  h1.edit { display: grid; grid-template-columns: 1fr 2fr 1fr; gap: 6px; white-space: normal; }
  .desc textarea { width: 100%; min-height: 9em; margin-bottom: .75rem; color: var(--fg); }
  .alt { width: calc(var(--w, 320px)); max-width: 100%; font-size: 13px; color: var(--line); margin-top: .75rem; }
  .bar { display: flex; gap: .75rem; align-items: center; flex-wrap: wrap; max-width: 60rem; margin: 2rem auto 0; padding: 0 1.25rem; }
  button { font: inherit; color: var(--fg); background: transparent; border: 1px solid var(--line); border-radius: 4px; padding: 4px 14px; cursor: pointer; }
  button.go { border-color: var(--accent); color: var(--accent); font-weight: bold; }
  .msg { color: var(--accent); } .hint { color: var(--line); font-size: 14px; }
  form.login { max-width: 22rem; margin: 6rem auto; display: grid; gap: .75rem; }
  form.login input { width: 100%; font-size: 1.1rem; padding: 6px 8px; }
  .inline { display: inline; margin: 0; }
</style>
<body>
<?php if (!$in): ?>
  <form class="login" method="post" action="admin.php">
    <input type="hidden" name="action" value="login">
    <div class="msg"><?= e($message) ?></div>
    <input type="password" name="password" autocomplete="current-password" placeholder="password" autofocus>
    <button class="go">Log in</button>
  </form>
<?php else: $v = current_values(); ?>
  <form method="post" action="admin.php">
    <input type="hidden" name="csrf" value="<?= e($_SESSION['csrf']) ?>">
    <main>
      <h1 class="edit"><input type="text" name="h1a" value="<?= e($v['h1a']) ?>" aria-label="heading, bold part"><input type="text" name="h1b" value="<?= e($v['h1b']) ?>" aria-label="heading, middle"><input type="text" name="h1c" value="<?= e($v['h1c']) ?>" aria-label="heading, grey end"></h1>
      <div class="shots">
        <div class="phone">
          <i class="l action"></i><i class="l vol-up"></i><i class="l vol-down"></i><i class="r side"></i>
          <img src="img/app-awp20.jpg" alt="">
        </div>
        <input class="alt" type="text" name="alt" value="<?= e($v['alt']) ?>" aria-label="image description">
      </div>
      <div class="desc">
        <textarea name="p1" aria-label="paragraph 1"><?= e($v['p1']) ?></textarea>
        <textarea name="p2" aria-label="paragraph 2"><?= e($v['p2']) ?></textarea>
        <textarea name="p3" aria-label="paragraph 3"><?= e($v['p3']) ?></textarea>
        <div class="hint">Allowed in the paragraphs: &lt;i&gt;, &lt;b&gt;, &lt;a href="https://…"&gt;. Everything else is stripped.</div>
      </div>
    </main>
    <div class="bar">
      <input type="text" name="title" value="<?= e($v['title']) ?>" aria-label="browser tab title" style="flex:1 1 16rem">
      <button class="go" name="action" value="save">Save</button>
      <button name="action" value="reset" onclick="return confirm('Back to the texts written in index.html?')">Defaults</button>
      <button name="action" value="logout">Log out</button>
      <a href="./" target="_blank">view page</a>
      <span class="msg"><?= e($message) ?></span>
    </div>
  </form>
<?php endif; ?>
</body>
</html>
