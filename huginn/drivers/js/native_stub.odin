#+build !js
// Native stub so shared generated component code can import driver_js on SSR
// builds without actually invoking browser RPC.
package driver_js

RPC_Callback :: proc(user: rawptr, body: []u8, err: string)

rpc_call :: proc(name: string, body: []u8, user: rawptr, cb: RPC_Callback) -> u32 {
	_ = name
	_ = body
	_ = user
	_ = cb
	return 0
}
