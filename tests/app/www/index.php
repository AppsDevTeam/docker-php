<?php
// Aplikace pro tests/app.sh: vypise, co od weboveho serveru dostala
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
if ($path === '/accel') {
	header('X-Accel-Redirect: ' . $_SERVER['X_ACCEL_LOCATION'] . 'soubory/dokument%20%C4%8D%3F.txt');
	header('Content-Type: application/x-test');
	header('Content-Disposition: attachment; filename="x.txt"');
	exit;
}
if ($path === '/own-headers') {
	header('Referrer-Policy: no-referrer');
	header('Cache-Control: no-store');
}
header('Content-Type: text/plain; charset=utf-8');
foreach (['REMOTE_ADDR', 'HTTPS', 'SERVER_PORT', 'HTTP_HOST', 'SCRIPT_NAME', 'REQUEST_URI', 'APP_TEST', 'HTTP_X_APP_DEBUG_ALLOWED',
	'HTTP_X_APP_PREPROD_ALLOWED', 'HTTP_X_FORWARDED_PORT', 'HTTP_X_FORWARDED_PROTO', 'X_ACCEL_ROOT'] as $name) {
	echo $name, '=', $_SERVER[$name] ?? '', "\n";
}
echo 'body=', strlen(file_get_contents('php://input')), "\n";
echo 'memory=', ini_get('memory_limit'), "\n";
echo 'proc_open=', (int) function_exists('proc_open'), (int) function_exists('exec'), "\n";
echo 'php=', PHP_SAPI, "\n";
