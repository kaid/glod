package server

// Application-level CLI hook. Apps register a handler from an @(init) proc;
// the generated main calls cli_run before starting the HTTP server.
Cli_Handler :: #type proc(args: []string) -> bool

@(private = "file")
_cli_handler: Cli_Handler

set_cli_handler :: proc(handler: Cli_Handler) {
	_cli_handler = handler
}

cli_run :: proc(args: []string) -> bool {
	if _cli_handler == nil || len(args) < 2 do return false
	return _cli_handler(args)
}
