import type { IncomingMessage } from "node:http";
import type { Duplex } from "node:stream";
import type { Plugin } from "vite";

export function forwardUpgrade(target: string): (request: IncomingMessage, socket: Duplex, head: Buffer) => void;
export function engineProxy(target: string | undefined): Plugin;
