<?php

// web.command: HTTP vypise, co server dostal, WebSocket jen potvrdi Upgrade a vraci, co prijde
$server = stream_socket_server('tcp://127.0.0.1:' . getenv('PORT'), $code, $error) ?: exit($error);
while (true) {
	$connection = @stream_socket_accept($server, -1);
	if (!$connection) {
		continue;
	}
	$head = '';
	while (($line = fgets($connection)) !== false && rtrim($line) !== '') {
		$head .= $line;
	}
	if (preg_match('/^Upgrade: websocket/mi', $head)) {
		fwrite($connection, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n");
		fwrite($connection, 'echo ' . fgets($connection));
	} else {
		$body = "argument=$argv[1]\nrequest=" . strtok($head, "\r") . "\n" . preg_replace('/^([A-Za-z-]+): /m', '$1=', str_replace("\r", '', $head));
		fwrite($connection, "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: " . strlen($body) . "\r\n\r\n$body");
	}
	fclose($connection);
}
