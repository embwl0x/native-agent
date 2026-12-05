// Blueprint: | `protocol-error.js` | Shared request and action failure identity |

export class ProtocolError extends Error {
  constructor(code, message, details = undefined) {
    super(message);
    this.name = "ProtocolError";
    this.code = code;
    this.details = details;
  }
}
