import { handle } from "./handler.js";
Deno.serve((req) => handle(req, (name: string) => Deno.env.get(name)));
