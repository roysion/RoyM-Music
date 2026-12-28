import Foundation

/// JavaScript prelude injected into each MusicFree plugin's JavaScriptCore
/// context. It implements the CommonJS loader, the MusicFree `env` object and
/// the small browser-like surface MusicFree plugins expect (axios, qs, he,
/// crypto-js, buffer, url, dayjs, cheerio, big-integer and timers). Network,
/// crypto and storage operations are delegated to the native bridge.
///
/// This is an original implementation written for RoyMMusic; it follows the
/// publicly documented MusicFree plugin protocol rather than embedding the
/// upstream JavaScript runtime.
enum MusicFreeJSPrelude {
    static let source: String = #"""
// RoyMMusic MusicFree plugin runtime prelude (original implementation).
// The host creates one JavaScriptCore context per plugin and injects the
// native bridge as globalThis.__mfNative before evaluating this file.
(function () {
  'use strict';

  var native = globalThis.__mfNative;
  if (!native) return;

  var appVersion = String(globalThis.__mfAppVersion || '1.0.0');
  var appLang = String(globalThis.__mfLang || 'zh_CN');
  delete globalThis.__mfNative;
  delete globalThis.__mfAppVersion;
  delete globalThis.__mfLang;

  // ---------------------------------------------------------------------
  // Small helpers
  // ---------------------------------------------------------------------

  function hasOwn(object, key) {
    return Object.prototype.hasOwnProperty.call(object, key);
  }

  function describeError(error) {
    if (error === null || error === undefined) return '未知错误';
    if (typeof error === 'string') return error;
    if (error.stack) return String(error.stack);
    if (error.message) return String(error.message);
    try { return String(error); } catch (e) { return '未知错误'; }
  }

  function pad2(value, width) {
    var text = String(Math.abs(Math.trunc(value)));
    while (text.length < (width || 2)) text = '0' + text;
    return text;
  }

  function trimSlash(value) {
    return String(value || '').replace(/\/+$/, '');
  }

  // ---------------------------------------------------------------------
  // UTF-8 / base64 / hex helpers
  // ---------------------------------------------------------------------

  function utf8Encode(value) {
    var text = String(value);
    var out = [];
    var i = 0;
    while (i < text.length) {
      var code = text.charCodeAt(i);
      if (code < 0x80) {
        out.push(code);
        i += 1;
      } else if (code < 0x800) {
        out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f));
        i += 1;
      } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
        var next = text.charCodeAt(i + 1);
        if (next >= 0xdc00 && next <= 0xdfff) {
          var point = 0x10000 + ((code & 0x3ff) << 10) + (next & 0x3ff);
          out.push(
            0xf0 | (point >> 18),
            0x80 | ((point >> 12) & 0x3f),
            0x80 | ((point >> 6) & 0x3f),
            0x80 | (point & 0x3f)
          );
          i += 2;
          continue;
        }
        out.push(0xef, 0xbf, 0xbd);
        i += 1;
      } else if (code >= 0xdc00 && code <= 0xdfff) {
        out.push(0xef, 0xbf, 0xbd);
        i += 1;
      } else {
        out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f));
        i += 1;
      }
    }
    return new Uint8Array(out);
  }

  function utf8Decode(bytes) {
    var data = toUint8Array(bytes);
    var out = '';
    var i = 0;
    while (i < data.length) {
      var first = data[i++];
      if (first < 0x80) {
        out += String.fromCharCode(first);
      } else if (first >= 0xc0 && first < 0xe0 && i < data.length) {
        out += String.fromCharCode(((first & 0x1f) << 6) | (data[i++] & 0x3f));
      } else if (first >= 0xe0 && first < 0xf0 && i + 1 < data.length) {
        out += String.fromCharCode(
          ((first & 0x0f) << 12) | ((data[i] & 0x3f) << 6) | (data[i + 1] & 0x3f)
        );
        i += 2;
      } else if (first >= 0xf0 && first < 0xf8 && i + 2 < data.length) {
        var point = ((first & 0x07) << 18) |
          ((data[i] & 0x3f) << 12) |
          ((data[i + 1] & 0x3f) << 6) |
          (data[i + 2] & 0x3f);
        i += 3;
        point -= 0x10000;
        out += String.fromCharCode(0xd800 | (point >> 10), 0xdc00 | (point & 0x3ff));
      } else {
        out += '\ufffd';
      }
    }
    return out;
  }

  var BASE64_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  function bytesToBase64(bytes) {
    var data = toUint8Array(bytes);
    var out = '';
    for (var i = 0; i < data.length; i += 3) {
      var a = data[i];
      var b = i + 1 < data.length ? data[i + 1] : 0;
      var c = i + 2 < data.length ? data[i + 2] : 0;
      out += BASE64_ALPHABET[a >> 2];
      out += BASE64_ALPHABET[((a & 3) << 4) | (b >> 4)];
      out += i + 1 < data.length ? BASE64_ALPHABET[((b & 15) << 2) | (c >> 6)] : '=';
      out += i + 2 < data.length ? BASE64_ALPHABET[c & 63] : '=';
    }
    return out;
  }

  var BASE64_LOOKUP = {};
  (function () {
    for (var i = 0; i < BASE64_ALPHABET.length; i += 1) {
      BASE64_LOOKUP[BASE64_ALPHABET.charAt(i)] = i;
    }
    BASE64_LOOKUP['-'] = 62;
    BASE64_LOOKUP['_'] = 63;
  })();

  function base64ToBytes(value) {
    var text = String(value === undefined || value === null ? '' : value);
    var out = [];
    var buffer = 0;
    var bits = 0;
    for (var i = 0; i < text.length; i += 1) {
      var ch = text.charAt(i);
      if (ch === '=') break;
      if (!hasOwn(BASE64_LOOKUP, ch)) continue;
      buffer = (buffer << 6) | BASE64_LOOKUP[ch];
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        out.push((buffer >> bits) & 0xff);
      }
    }
    return new Uint8Array(out);
  }

  function bytesToHex(bytes) {
    var data = toUint8Array(bytes);
    var out = '';
    for (var i = 0; i < data.length; i += 1) {
      out += (data[i] < 16 ? '0' : '') + data[i].toString(16);
    }
    return out;
  }

  function hexToBytes(value) {
    var text = String(value || '').replace(/[^0-9a-fA-F]/g, '');
    if (text.length % 2 !== 0) text = '0' + text;
    var out = new Uint8Array(text.length / 2);
    for (var i = 0; i < out.length; i += 1) {
      out[i] = parseInt(text.substr(i * 2, 2), 16) || 0;
    }
    return out;
  }

  function toUint8Array(value) {
    if (value === null || value === undefined) return new Uint8Array(0);
    if (value instanceof Uint8Array) return value;
    if (value instanceof ArrayBuffer) return new Uint8Array(value);
    if (ArrayBuffer.isView && ArrayBuffer.isView(value)) {
      return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    }
    if (Array.isArray(value)) return new Uint8Array(value);
    if (typeof value === 'string') return utf8Encode(value);
    if (value && value._bytes instanceof Uint8Array) return value._bytes;
    if (value && value.buffer instanceof ArrayBuffer) {
      return new Uint8Array(value.buffer);
    }
    return new Uint8Array(0);
  }

  function toArrayBuffer(bytes) {
    var data = toUint8Array(bytes);
    var copy = new Uint8Array(data.length);
    copy.set(data);
    return copy.buffer;
  }

  // ---------------------------------------------------------------------
  // Buffer (enough of the Node API for plugins and crypto helpers)
  // ---------------------------------------------------------------------

  function normalizeEncoding(encoding) {
    var value = String(encoding || 'utf8').toLowerCase().replace(/[-_]/g, '');
    if (value === 'utf8') return 'utf8';
    if (value === 'hex') return 'hex';
    if (value === 'base64') return 'base64';
    if (value === 'base64url') return 'base64url';
    if (value === 'latin1' || value === 'binary') return 'latin1';
    if (value === 'ascii') return 'ascii';
    if (value === 'ucs2' || value === 'utf16le') return 'utf16le';
    if (value === 'utf16be') return 'utf16be';
    return 'utf8';
  }

  function decodeStringToBytes(value, encoding) {
    var kind = normalizeEncoding(encoding);
    if (kind === 'hex') return hexToBytes(value);
    if (kind === 'base64') return base64ToBytes(value);
    if (kind === 'base64url') {
      var normalized = String(value).replace(/-/g, '+').replace(/_/g, '/');
      while (normalized.length % 4 !== 0) normalized += '=';
      return base64ToBytes(normalized);
    }
    if (kind === 'latin1') {
      var out = new Uint8Array(String(value).length);
      for (var i = 0; i < out.length; i += 1) out[i] = String(value).charCodeAt(i) & 0xff;
      return out;
    }
    if (kind === 'ascii') {
      var ascii = new Uint8Array(String(value).length);
      for (var j = 0; j < ascii.length; j += 1) ascii[j] = String(value).charCodeAt(j) & 0x7f;
      return ascii;
    }
    if (kind === 'utf16le' || kind === 'utf16be') {
      var text = String(value);
      var bytes = new Uint8Array(text.length * 2);
      for (var k = 0; k < text.length; k += 1) {
        var code = text.charCodeAt(k);
        var high = (code >> 8) & 0xff;
        var low = code & 0xff;
        if (kind === 'utf16le') {
          bytes[k * 2] = low;
          bytes[k * 2 + 1] = high;
        } else {
          bytes[k * 2] = high;
          bytes[k * 2 + 1] = low;
        }
      }
      return bytes;
    }
    return utf8Encode(value);
  }

  function encodeBytesToString(bytes, encoding) {
    var data = toUint8Array(bytes);
    var kind = normalizeEncoding(encoding);
    if (kind === 'hex') return bytesToHex(data);
    if (kind === 'base64') return bytesToBase64(data);
    if (kind === 'base64url') {
      return bytesToBase64(data).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    }
    if (kind === 'latin1' || kind === 'ascii') {
      var out = '';
      for (var i = 0; i < data.length; i += 1) out += String.fromCharCode(data[i]);
      return out;
    }
    if (kind === 'utf16le' || kind === 'utf16be') {
      var text = '';
      for (var j = 0; j + 1 < data.length; j += 2) {
        var code = kind === 'utf16le' ? data[j] | (data[j + 1] << 8) : (data[j] << 8) | data[j + 1];
        text += String.fromCharCode(code);
      }
      return text;
    }
    return utf8Decode(data);
  }

  function BufferCtor(value, encodingOrOffset, length) {
    if (typeof value === 'number') return BufferCtor.alloc(value);
    if (value === undefined || value === null) return BufferCtor.alloc(0);
    return BufferCtor.from(value, encodingOrOffset, length);
  }

  var BufferProto = Object.create(Uint8Array.prototype);
  BufferProto.constructor = BufferCtor;
  BufferCtor.prototype = BufferProto;

  function asBuffer(view) {
    var target = view instanceof Uint8Array ? view : new Uint8Array(toUint8Array(view));
    if (Object.getPrototypeOf(target) !== BufferProto) {
      try { Object.setPrototypeOf(target, BufferProto); } catch (e) { /* ignore */ }
    }
    return target;
  }

  BufferCtor.from = function (value, encodingOrOffset, length) {
    if (typeof value === 'string') {
      return asBuffer(decodeStringToBytes(value, encodingOrOffset));
    }
    if (value instanceof ArrayBuffer) {
      var offset = typeof encodingOrOffset === 'number' ? encodingOrOffset : 0;
      var viewLength = typeof length === 'number' ? length : value.byteLength - offset;
      return asBuffer(new Uint8Array(value, offset, viewLength));
    }
    if (value instanceof Uint8Array) {
      var copy = new Uint8Array(value.length);
      copy.set(value);
      return asBuffer(copy);
    }
    if (ArrayBuffer.isView && ArrayBuffer.isView(value)) {
      var typed = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
      var typedCopy = new Uint8Array(typed.length);
      typedCopy.set(typed);
      return asBuffer(typedCopy);
    }
    if (Array.isArray(value)) return asBuffer(new Uint8Array(value));
    if (value && value.type === 'Buffer' && Array.isArray(value.data)) {
      return asBuffer(new Uint8Array(value.data));
    }
    if (value && value._bytes instanceof Uint8Array) {
      var wordCopy = new Uint8Array(value._bytes.length);
      wordCopy.set(value._bytes);
      return asBuffer(wordCopy);
    }
    if (value && typeof value.length === 'number') return asBuffer(new Uint8Array(value));
    return BufferCtor.alloc(0);
  };

  BufferCtor.alloc = function (size, fill, encoding) {
    var count = Math.max(0, Number(size) || 0);
    var buffer = asBuffer(new Uint8Array(count));
    if (fill !== undefined && fill !== null) buffer.fill(fill, 0, count, encoding);
    return buffer;
  };
  BufferCtor.allocUnsafe = BufferCtor.alloc;
  BufferCtor.allocUnsafeSlow = BufferCtor.alloc;

  BufferCtor.isBuffer = function (value) {
    return value instanceof BufferCtor;
  };

  BufferCtor.byteLength = function (value, encoding) {
    if (value instanceof ArrayBuffer) return value.byteLength;
    if (ArrayBuffer.isView && ArrayBuffer.isView(value)) return value.byteLength;
    if (typeof value === 'string') return decodeStringToBytes(value, encoding).length;
    if (value && typeof value.length === 'number') return value.length;
    return 0;
  };

  BufferCtor.concat = function (list, totalLength) {
    var arrays = [];
    var total = 0;
    for (var i = 0; i < (list ? list.length : 0); i += 1) {
      var item = toUint8Array(list[i]);
      arrays.push(item);
      total += item.length;
    }
    var size = typeof totalLength === 'number' ? totalLength : total;
    var out = asBuffer(new Uint8Array(Math.max(0, size)));
    var offset = 0;
    for (var j = 0; j < arrays.length && offset < out.length; j += 1) {
      var take = Math.min(arrays[j].length, out.length - offset);
      out.set(arrays[j].subarray(0, take), offset);
      offset += take;
    }
    return out;
  };

  BufferCtor.compare = function (a, b) {
    var left = toUint8Array(a);
    var right = toUint8Array(b);
    var count = Math.min(left.length, right.length);
    for (var i = 0; i < count; i += 1) {
      if (left[i] !== right[i]) return left[i] < right[i] ? -1 : 1;
    }
    return left.length === right.length ? 0 : (left.length < right.length ? -1 : 1);
  };

  BufferCtor.isEncoding = function (encoding) {
    var known = ['utf8', 'utf-8', 'hex', 'base64', 'base64url', 'latin1', 'binary', 'ascii', 'ucs2', 'ucs-2', 'utf16le', 'utf-16le'];
    return known.indexOf(String(encoding).toLowerCase()) >= 0;
  };

  BufferProto.toString = function (encoding, start, end) {
    var data = this;
    var begin = start === undefined ? 0 : Math.max(0, Number(start) || 0);
    var finish = end === undefined ? data.length : Math.min(data.length, Number(end) || 0);
    if (finish < begin) finish = begin;
    return encodeBytesToString(data.subarray(begin, finish), encoding);
  };

  BufferProto.slice = function (start, end) {
    var begin = start === undefined ? 0 : (Number(start) || 0);
    var finish = end === undefined ? this.length : (Number(end) || 0);
    if (begin < 0) begin = Math.max(0, this.length + begin);
    if (finish < 0) finish = Math.max(0, this.length + finish);
    return asBuffer(this.subarray(begin, Math.min(finish, this.length)));
  };
  BufferProto.subarray = function (start, end) {
    return asBuffer(Uint8Array.prototype.subarray.call(this, start, end));
  };

  BufferProto.copy = function (target, targetStart, start, end) {
    var destination = target;
    var targetOffset = targetStart === undefined ? 0 : Math.max(0, Number(targetStart) || 0);
    var sourceStart = start === undefined ? 0 : Math.max(0, Number(start) || 0);
    var sourceEnd = end === undefined ? this.length : Math.min(this.length, Number(end) || 0);
    var chunk = this.subarray(sourceStart, sourceEnd);
    var available = Math.max(0, destination.length - targetOffset);
    var take = Math.min(chunk.length, available);
    for (var i = 0; i < take; i += 1) destination[targetOffset + i] = chunk[i];
    return take;
  };

  BufferProto.fill = function (value, start, end, encoding) {
    var begin = start === undefined ? 0 : Math.max(0, Number(start) || 0);
    var finish = end === undefined ? this.length : Math.min(this.length, Number(end) || 0);
    if (finish < begin) finish = begin;
    if (typeof value === 'string') {
      var bytes = decodeStringToBytes(value, encoding);
      if (bytes.length === 0) return this;
      for (var i = begin; i < finish; i += 1) this[i] = bytes[(i - begin) % bytes.length];
    } else {
      var byte = Number(value) & 0xff;
      for (var j = begin; j < finish; j += 1) this[j] = byte;
    }
    return this;
  };

  BufferProto.equals = function (other) {
    return BufferCtor.compare(this, other) === 0;
  };

  BufferProto.compare = function (other) {
    return BufferCtor.compare(this, other);
  };

  BufferProto.write = function (string, offset, length, encoding) {
    var start = typeof offset === 'number' ? offset : 0;
    var count = typeof length === 'number' ? length : this.length - start;
    var enc = typeof length === 'string' ? length : encoding;
    var bytes = decodeStringToBytes(String(string), enc);
    var take = Math.min(bytes.length, count, this.length - start);
    for (var i = 0; i < take; i += 1) this[start + i] = bytes[i];
    return take;
  };

  BufferProto.indexOf = function (value, byteOffset, encoding) {
    var bytes = typeof value === 'number'
      ? new Uint8Array([value & 0xff])
      : (typeof value === 'string' ? decodeStringToBytes(value, encoding) : toUint8Array(value));
    var start = byteOffset === undefined ? 0 : Math.max(0, Number(byteOffset) || 0);
    if (bytes.length === 0) return Math.min(start, this.length);
    for (var i = start; i + bytes.length <= this.length; i += 1) {
      var match = true;
      for (var j = 0; j < bytes.length; j += 1) {
        if (this[i + j] !== bytes[j]) { match = false; break; }
      }
      if (match) return i;
    }
    return -1;
  };

  BufferProto.includes = function (value, byteOffset, encoding) {
    return this.indexOf(value, byteOffset, encoding) !== -1;
  };

  BufferProto.reverse = function () {
    Uint8Array.prototype.reverse.call(this);
    return this;
  };

  function readUIntBE(bytes, offset, byteLength) {
    var value = 0;
    for (var i = 0; i < byteLength; i += 1) {
      value = value * 256 + (bytes[offset + i] || 0);
      if (!isFinite(value)) return 0;
    }
    return value;
  }

  function readUIntLE(bytes, offset, byteLength) {
    var value = 0;
    var factor = 1;
    for (var i = 0; i < byteLength; i += 1) {
      value += (bytes[offset + i] || 0) * factor;
      factor *= 256;
    }
    return value;
  }

  function writeUIntBE(bytes, value, offset, byteLength) {
    var remaining = Number(value) || 0;
    for (var i = byteLength - 1; i >= 0; i -= 1) {
      bytes[offset + i] = remaining % 256;
      remaining = Math.floor(remaining / 256);
    }
    return offset + byteLength;
  }

  function writeUIntLE(bytes, value, offset, byteLength) {
    var remaining = Number(value) || 0;
    for (var i = 0; i < byteLength; i += 1) {
      bytes[offset + i] = remaining % 256;
      remaining = Math.floor(remaining / 256);
    }
    return offset + byteLength;
  }

  function defineBufferReader(name, byteLength, littleEndian, signed) {
    BufferProto[name] = function (offset) {
      var start = Number(offset) || 0;
      if (start < 0 || start + byteLength > this.length) throw new RangeError('Index out of range');
      var raw = littleEndian ? readUIntLE(this, start, byteLength) : readUIntBE(this, start, byteLength);
      if (signed) {
        var limit = Math.pow(2, byteLength * 8 - 1);
        if (raw >= limit) raw -= limit * 2;
      }
      return raw;
    };
  }

  defineBufferReader('readUInt8', 1, false, false);
  defineBufferReader('readUInt16BE', 2, false, false);
  defineBufferReader('readUInt16LE', 2, true, false);
  defineBufferReader('readUInt32BE', 4, false, false);
  defineBufferReader('readUInt32LE', 4, true, false);
  defineBufferReader('readInt8', 1, false, true);
  defineBufferReader('readInt16BE', 2, false, true);
  defineBufferReader('readInt16LE', 2, true, true);
  defineBufferReader('readInt32BE', 4, false, true);
  defineBufferReader('readInt32LE', 4, true, true);

  BufferProto.readUIntBE = function (offset, byteLength) {
    var start = Number(offset) || 0;
    if (start + byteLength > this.length) throw new RangeError('Index out of range');
    return readUIntBE(this, start, byteLength);
  };
  BufferProto.readUIntLE = function (offset, byteLength) {
    var start = Number(offset) || 0;
    if (start + byteLength > this.length) throw new RangeError('Index out of range');
    return readUIntLE(this, start, byteLength);
  };
  BufferProto.readIntBE = function (offset, byteLength) {
    var start = Number(offset) || 0;
    if (start + byteLength > this.length) throw new RangeError('Index out of range');
    var raw = readUIntBE(this, start, byteLength);
    var limit = Math.pow(2, byteLength * 8 - 1);
    if (raw >= limit) raw -= limit * 2;
    return raw;
  };
  BufferProto.readIntLE = function (offset, byteLength) {
    var start = Number(offset) || 0;
    if (start + byteLength > this.length) throw new RangeError('Index out of range');
    var raw = readUIntLE(this, start, byteLength);
    var limit = Math.pow(2, byteLength * 8 - 1);
    if (raw >= limit) raw -= limit * 2;
    return raw;
  };

  BufferProto.writeUInt8 = function (value, offset) { return writeUIntBE(this, value, Number(offset) || 0, 1); };
  BufferProto.writeUInt16BE = function (value, offset) { return writeUIntBE(this, value, Number(offset) || 0, 2); };
  BufferProto.writeUInt16LE = function (value, offset) { return writeUIntLE(this, value, Number(offset) || 0, 2); };
  BufferProto.writeUInt32BE = function (value, offset) { return writeUIntBE(this, value, Number(offset) || 0, 4); };
  BufferProto.writeUInt32LE = function (value, offset) { return writeUIntLE(this, value, Number(offset) || 0, 4); };
  BufferProto.writeInt32BE = function (value, offset) {
    var normalized = Number(value) < 0 ? Number(value) + 4294967296 : Number(value);
    return writeUIntBE(this, normalized, Number(offset) || 0, 4);
  };
  BufferProto.writeInt32LE = function (value, offset) {
    var normalized = Number(value) < 0 ? Number(value) + 4294967296 : Number(value);
    return writeUIntLE(this, normalized, Number(offset) || 0, 4);
  };
  BufferProto.writeUIntBE = function (value, offset, byteLength) {
    return writeUIntBE(this, value, Number(offset) || 0, byteLength);
  };
  BufferProto.writeUIntLE = function (value, offset, byteLength) {
    return writeUIntLE(this, value, Number(offset) || 0, byteLength);
  };

  BufferProto.toJSON = function () {
    return { type: 'Buffer', data: Array.prototype.slice.call(this) };
  };

  Object.defineProperty(BufferProto, 'parent', {
    get: function () { return this.buffer; },
    configurable: true
  });

  globalThis.Buffer = BufferCtor;

  // ---------------------------------------------------------------------
  // URLSearchParams / URL
  // ---------------------------------------------------------------------

  function encodeFormComponent(value) {
    return encodeURIComponent(String(value))
      .replace(/[!'()~]/g, function (character) {
        return '%' + character.charCodeAt(0).toString(16).toUpperCase();
      })
      .replace(/%20/g, '+');
  }

  function decodeFormComponent(value) {
    var text = String(value).replace(/\+/g, ' ');
    try { return decodeURIComponent(text); } catch (e) { return text; }
  }

  function URLSearchParams(init) {
    this._pairs = [];
    this._owner = null;
    if (init === undefined || init === null) return;
    if (init instanceof URLSearchParams) {
      init._pairs.forEach(function (pair) { this.append(pair[0], pair[1]); }, this);
      return;
    }
    if (typeof init === 'string') {
      var text = init.charAt(0) === '?' ? init.slice(1) : init;
      if (!text) return;
      text.split('&').forEach(function (part) {
        if (!part) return;
        var index = part.indexOf('=');
        if (index === -1) this.append(decodeFormComponent(part), '');
        else this.append(
          decodeFormComponent(part.slice(0, index)),
          decodeFormComponent(part.slice(index + 1))
        );
      }, this);
      return;
    }
    if (Array.isArray(init)) {
      init.forEach(function (pair) {
        if (pair && pair.length >= 2) this.append(pair[0], pair[1]);
      }, this);
      return;
    }
    if (typeof init === 'object') {
      Object.keys(init).forEach(function (key) {
        this.append(key, init[key]);
      }, this);
    }
  }

  URLSearchParams.prototype._notify = function () {
    if (this._owner) this._owner._syncSearchFromParams(this.toString());
  };

  URLSearchParams.prototype.append = function (name, value) {
    this._pairs.push([String(name), String(value)]);
    this._notify();
  };

  URLSearchParams.prototype['delete'] = function (name) {
    var key = String(name);
    this._pairs = this._pairs.filter(function (pair) { return pair[0] !== key; });
    this._notify();
  };

  URLSearchParams.prototype.get = function (name) {
    var key = String(name);
    for (var i = 0; i < this._pairs.length; i += 1) {
      if (this._pairs[i][0] === key) return this._pairs[i][1];
    }
    return null;
  };

  URLSearchParams.prototype.getAll = function (name) {
    var key = String(name);
    return this._pairs.filter(function (pair) { return pair[0] === key; })
      .map(function (pair) { return pair[1]; });
  };

  URLSearchParams.prototype.has = function (name) {
    var key = String(name);
    return this._pairs.some(function (pair) { return pair[0] === key; });
  };

  URLSearchParams.prototype.set = function (name, value) {
    var key = String(name);
    var text = String(value);
    var found = false;
    var next = [];
    this._pairs.forEach(function (pair) {
      if (pair[0] !== key) {
        next.push(pair);
      } else if (!found) {
        found = true;
        next.push([key, text]);
      }
    });
    if (!found) next.push([key, text]);
    this._pairs = next;
    this._notify();
  };

  URLSearchParams.prototype.sort = function () {
    this._pairs.sort(function (left, right) {
      if (left[0] === right[0]) return 0;
      return left[0] < right[0] ? -1 : 1;
    });
    this._notify();
  };

  URLSearchParams.prototype.forEach = function (callback, thisArg) {
    for (var i = 0; i < this._pairs.length; i += 1) {
      callback.call(thisArg, this._pairs[i][1], this._pairs[i][0], this);
    }
  };

  URLSearchParams.prototype.entries = function () {
    var pairs = this._pairs.slice();
    var index = 0;
    return {
      next: function () {
        if (index >= pairs.length) return { done: true, value: undefined };
        return { done: false, value: [pairs[index][0], pairs[index][1]] };
      }
    };
  };
  URLSearchParams.prototype.keys = function () {
    var iterator = this.entries();
    return {
      next: function () {
        var step = iterator.next();
        if (step.done) return step;
        return { done: false, value: step.value[0] };
      }
    };
  };
  URLSearchParams.prototype.values = function () {
    var iterator = this.entries();
    return {
      next: function () {
        var step = iterator.next();
        if (step.done) return step;
        return { done: false, value: step.value[1] };
      }
    };
  };
  URLSearchParams.prototype[Symbol.iterator] = URLSearchParams.prototype.entries;

  URLSearchParams.prototype.toString = function () {
    return this._pairs.map(function (pair) {
      return encodeFormComponent(pair[0]) + '=' + encodeFormComponent(pair[1]);
    }).join('&');
  };

  function urlParseAbsolute(input) {
    var text = String(input);
    var match = /^([a-zA-Z][a-zA-Z0-9+.-]*:)(?:\/\/([^\/?#]*))?([^?#]*)(\?[^#]*)?(#.*)?$/.exec(text);
    if (!match) return null;
    var authority = match[2] === undefined ? null : match[2];
    var username = '';
    var password = '';
    var hostname = '';
    var port = '';
    if (authority !== null) {
      var at = authority.lastIndexOf('@');
      var hostPart = authority;
      if (at !== -1) {
        var userInfo = authority.slice(0, at);
        hostPart = authority.slice(at + 1);
        var colon = userInfo.indexOf(':');
        if (colon === -1) {
          username = userInfo;
        } else {
          username = userInfo.slice(0, colon);
          password = userInfo.slice(colon + 1);
        }
      }
      if (hostPart.charAt(0) === '[') {
        var close = hostPart.indexOf(']');
        if (close !== -1) {
          hostname = hostPart.slice(0, close + 1);
          if (hostPart.charAt(close + 1) === ':') port = hostPart.slice(close + 2);
        } else {
          hostname = hostPart;
        }
      } else {
        var hostColon = hostPart.lastIndexOf(':');
        if (hostColon !== -1 && hostPart.indexOf(':') === hostColon) {
          hostname = hostPart.slice(0, hostColon);
          port = hostPart.slice(hostColon + 1);
        } else {
          hostname = hostPart;
        }
      }
    }
    var pathname = match[3] || '';
    if (authority !== null && !pathname) pathname = '/';
    return {
      protocol: match[1].toLowerCase(),
      hasAuthority: authority !== null,
      username: username,
      password: password,
      hostname: hostname.toLowerCase(),
      port: port,
      pathname: pathname,
      search: match[4] || '',
      hash: match[5] || ''
    };
  }

  function normalizeURLPath(path) {
    var text = String(path);
    var segments = text.split('/');
    var stack = [];
    for (var i = 0; i < segments.length; i += 1) {
      var segment = segments[i];
      if (segment === '.' || segment === '') {
        if (segment === '' && i === 0) stack.push('');
        continue;
      }
      if (segment === '..') {
        if (stack.length > 1) stack.pop();
        continue;
      }
      stack.push(segment);
    }
    var result = stack.join('/');
    if (text.charAt(0) === '/' && result.charAt(0) !== '/') result = '/' + result;
    if (result === '') result = '/';
    return result;
  }

  function resolveURLText(input, baseText) {
    var text = String(input);
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(text)) return text;
    var base = urlParseAbsolute(baseText);
    if (!base) return text;
    if (base.hasAuthority) {
      var origin = base.protocol + '//' + base.hostname + (base.port ? ':' + base.port : '');
      if (text.slice(0, 2) === '//') return base.protocol + text;
      if (text.charAt(0) === '/') return origin + normalizeURLPath(text);
      if (text.charAt(0) === '#') {
        return origin + base.pathname + base.search + text;
      }
      if (text.charAt(0) === '?') return origin + base.pathname + text;
      if (text === '') return origin + base.pathname + base.search;
      var slash = base.pathname.lastIndexOf('/');
      var directory = slash === -1 ? '/' : base.pathname.slice(0, slash + 1);
      return origin + normalizeURLPath(directory + text);
    }
    return text;
  }

  function buildURLHref(parts) {
    var href = parts.protocol;
    if (parts.hasAuthority) {
      href += '//';
      if (parts.username || parts.password) {
        href += parts.username + (parts.password ? ':' + parts.password : '') + '@';
      }
      href += parts.hostname;
      if (parts.port) href += ':' + parts.port;
    }
    href += parts.pathname;
    href += parts.search;
    href += parts.hash;
    return href;
  }

  function URL(input, base) {
    if (!(this instanceof URL)) throw new TypeError('URL must be constructed with new');
    var text = String(input);
    if (base !== undefined && base !== null) {
      text = resolveURLText(text, base instanceof URL ? base.href : String(base));
    }
    var parsed = urlParseAbsolute(text);
    if (!parsed) throw new TypeError('Invalid URL: ' + String(input));
    this._protocol = parsed.protocol;
    this._hasAuthority = parsed.hasAuthority;
    this._username = parsed.username;
    this._password = parsed.password;
    this._hostname = parsed.hostname;
    this._port = parsed.port;
    this._pathname = parsed.pathname;
    this._search = parsed.search;
    this._hash = parsed.hash;
    this._searchParams = new URLSearchParams(this._search);
    this._searchParams._owner = this;
  }

  Object.defineProperty(URL.prototype, 'href', {
    get: function () {
      return buildURLHref({
        protocol: this._protocol,
        hasAuthority: this._hasAuthority,
        username: this._username,
        password: this._password,
        hostname: this._hostname,
        port: this._port,
        pathname: this._pathname,
        search: this._search,
        hash: this._hash
      });
    },
    set: function (value) {
      var next = new URL(String(value));
      this._protocol = next._protocol;
      this._hasAuthority = next._hasAuthority;
      this._username = next._username;
      this._password = next._password;
      this._hostname = next._hostname;
      this._port = next._port;
      this._pathname = next._pathname;
      this._search = next._search;
      this._hash = next._hash;
      this._searchParams = new URLSearchParams(this._search);
      this._searchParams._owner = this;
    }
  });

  function stringURLProperty(name, field, transform) {
    Object.defineProperty(URL.prototype, name, {
      get: function () { return this[field]; },
      set: function (value) {
        this[field] = transform ? transform(String(value)) : String(value);
      }
    });
  }

  stringURLProperty('protocol', '_protocol', function (value) {
    return value.endsWith(':') ? value.toLowerCase() : (value.toLowerCase() + ':');
  });
  stringURLProperty('username', '_username');
  stringURLProperty('password', '_password');
  stringURLProperty('hostname', '_hostname', function (value) { return value.toLowerCase(); });
  stringURLProperty('port', '_port');
  stringURLProperty('pathname', '_pathname', function (value) {
    return value.charAt(0) === '/' ? value : '/' + value;
  });
  stringURLProperty('hash', '_hash', function (value) {
    if (!value) return '';
    return value.charAt(0) === '#' ? value : '#' + value;
  });

  Object.defineProperty(URL.prototype, 'search', {
    get: function () { return this._search; },
    set: function (value) {
      var text = String(value);
      if (!text) {
        this._search = '';
      } else {
        this._search = text.charAt(0) === '?' ? text : '?' + text;
      }
      this._searchParams = new URLSearchParams(this._search);
      this._searchParams._owner = this;
    }
  });

  URL.prototype._syncSearchFromParams = function (serialized) {
    this._search = serialized ? '?' + serialized : '';
  };

  Object.defineProperty(URL.prototype, 'host', {
    get: function () {
      return this._hostname + (this._port ? ':' + this._port : '');
    },
    set: function (value) {
      var text = String(value);
      var colon = text.lastIndexOf(':');
      if (colon !== -1 && text.indexOf(':') === colon) {
        this._hostname = text.slice(0, colon).toLowerCase();
        this._port = text.slice(colon + 1);
      } else {
        this._hostname = text.toLowerCase();
      }
    }
  });

  Object.defineProperty(URL.prototype, 'origin', {
    get: function () {
      if (this._protocol === 'http:' || this._protocol === 'https:' || this._protocol === 'ws:' || this._protocol === 'wss:') {
        return this._protocol + '//' + this.host;
      }
      return 'null';
    }
  });

  Object.defineProperty(URL.prototype, 'searchParams', {
    get: function () { return this._searchParams; }
  });

  URL.prototype.toString = function () { return this.href; };
  URL.prototype.toJSON = function () { return this.href; };

  URL.canParse = function (input, base) {
    try { new URL(input, base); return true; } catch (e) { return false; }
  };
  URL.parse = function (input, base) {
    try { return new URL(input, base); } catch (e) { return null; }
  };

  globalThis.URL = URL;
  globalThis.URLSearchParams = URLSearchParams;

  // ---------------------------------------------------------------------
  // qs
  // ---------------------------------------------------------------------

  var qs = (function () {
    function decode(value) {
      var text = String(value).replace(/\+/g, ' ');
      try { return decodeURIComponent(text); } catch (e) { return text; }
    }

    function defaultEncoder(value) {
      return encodeURIComponent(String(value));
    }

    function parseKeyChain(rawKey) {
      var chain = [rawKey];
      var text = rawKey;
      var match = /\[([^\]]*)\]/.exec(text);
      if (!match) return chain;
      chain = [text.slice(0, match.index)];
      var rest = text.slice(match.index);
      var parts = rest.match(/\[([^\]]*)\]/g) || [];
      parts.forEach(function (part) {
        chain.push(part.slice(1, -1));
      });
      return chain;
    }

    function assignPath(target, chain, value) {
      var key = chain[0];
      if (chain.length === 1) {
        if (key === '') {
          target.push(value);
        } else if (hasOwn(target, key)) {
          if (!Array.isArray(target[key])) target[key] = [target[key]];
          target[key].push(value);
        } else {
          target[key] = value;
        }
        return;
      }
      var nextKey = chain[1];
      var expectingArray = /^\d*$/.test(nextKey);
      var current = target[key];
      if (!hasOwn(target, key) || typeof current !== 'object' || current === null || (!Array.isArray(current) && expectingArray)) {
        target[key] = expectingArray ? [] : {};
      }
      assignPath(target[key], chain.slice(1), value);
    }

    function stringifyValue(value) {
      if (value instanceof Date) return value.toISOString();
      return String(value);
    }

    function stringify(object, options) {
      if (object === null || object === undefined) return '';
      options = options || {};
      var encoder = typeof options.encoder === 'function' ? options.encoder : defaultEncoder;
      var arrayFormat = options.arrayFormat || 'indices';
      var delimiter = options.delimiter || '&';
      var pairs = [];
      function push(name, value) {
        pairs.push(encoder(name) + '=' + encoder(stringifyValue(value)));
      }
      function walk(value, path) {
        if (value === undefined) return;
        if (value === null) { pairs.push(encoder(path) + '='); return; }
        if (Array.isArray(value)) {
          value.forEach(function (item, index) {
            var name = path + (arrayFormat === 'brackets' ? '[]' : arrayFormat === 'repeat' ? '' : '[' + index + ']');
            if (item !== null && typeof item === 'object' && !(item instanceof Date)) walk(item, name);
            else if (item === null) pairs.push(encoder(name) + '=');
            else push(name, item);
          });
          return;
        }
        if (value instanceof Date) { push(path, value.toISOString()); return; }
        if (typeof value === 'object') {
          var keys = Object.keys(value).sort(options.sort ? undefined : undefined);
          keys.forEach(function (key) { walk(value[key], path ? path + '[' + key + ']' : key); });
          return;
        }
        push(path, value);
      }
      if (Array.isArray(object)) {
        object.forEach(function (value, index) {
          if (value !== null && typeof value === 'object' && !(value instanceof Date)) walk(value, '[' + index + ']');
          else push(String(index), value);
        });
      } else {
        Object.keys(object).forEach(function (key) {
          if (object[key] !== undefined) walk(object[key], key);
        });
      }
      return pairs.join(delimiter);
    }

    function parse(string, options) {
      if (!string) return {};
      options = options || {};
      var delimiter = options.delimiter || '&';
      var result = {};
      var parts = String(string).split(delimiter);
      parts.forEach(function (part) {
        if (!part) return;
        var index = part.indexOf('=');
        var rawKey = index === -1 ? part : part.slice(0, index);
        var rawValue = index === -1 ? '' : part.slice(index + 1);
        var key = decode(rawKey);
        var value = decode(rawValue);
        var chain = parseKeyChain(key);
        assignPath(result, chain, value);
      });
      return result;
    }

    return {
      stringify: stringify,
      parse: parse,
      encode: defaultEncoder,
      decode: decode
    };
  })();

  // ---------------------------------------------------------------------
  // he
  // ---------------------------------------------------------------------

  var he = (function () {
    var named = {
      amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0',
      copy: '\u00a9', reg: '\u00ae', trade: '\u2122', hellip: '\u2026',
      mdash: '\u2014', ndash: '\u2013', ldquo: '\u201c', rdquo: '\u201d',
      lsquo: '\u2018', rsquo: '\u2019', laquo: '\u00ab', raquo: '\u00bb',
      middot: '\u00b7', bull: '\u2022', times: '\u00d7', divide: '\u00f7',
      deg: '\u00b0', plusmn: '\u00b1', euro: '\u20ac', pound: '\u00a3',
      yen: '\u00a5', cent: '\u00a2', sect: '\u00a7', para: '\u00b6',
      frac12: '\u00bd', frac14: '\u00bc', frac34: '\u00be', sup2: '\u00b2',
      sup3: '\u00b3', micro: '\u00b5', iexcl: '\u00a1', iquest: '\u00bf',
      prime: '\u2032', Prime: '\u2033', ensp: '\u2002', emsp: '\u2003',
      thinsp: '\u2009', zwnj: '\u200c', zwj: '\u200d', lrm: '\u200e', rlm: '\u200f',
      hearts: '\u2665', spades: '\u2660', clubs: '\u2663', diams: '\u2666',
      arrow: '\u2192', larr: '\u2190', uarr: '\u2191', darr: '\u2193',
      harr: '\u2194', crarr: '\u21b5', le: '\u2264', ge: '\u2265', ne: '\u2260',
      infin: '\u221e', asymp: '\u2248', equiv: '\u2261', sum: '\u2211', prod: '\u220f',
      radic: '\u221a', int: '\u222b', part: '\u2202', nabla: '\u2207'
    };
    var reverse = { '&': 'amp', '<': 'lt', '>': 'gt', '"': 'quot', "'": 'apos' };

    function decode(text) {
      return String(text === undefined || text === null ? '' : text).replace(/&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);?/g, function (match, body) {
        if (body.charAt(0) === '#') {
          var code = body.charAt(1).toLowerCase() === 'x'
            ? parseInt(body.slice(2), 16)
            : parseInt(body.slice(1), 10);
          if (!isFinite(code) || code <= 0 || code > 0x10ffff) return match;
          if (code >= 0xd800 && code <= 0xdfff) return match;
          try { return String.fromCodePoint(code); } catch (e) { return match; }
        }
        return hasOwn(named, body) ? named[body] : match;
      });
    }

    function encode(text, options) {
      options = options || {};
      return String(text === undefined || text === null ? '' : text).replace(/[&<>"']/g, function (character) {
        if (options.useNamedReferences) return '&' + reverse[character] + ';';
        return '&#' + character.charCodeAt(0) + ';';
      });
    }

    return { decode: decode, encode: encode };
  })();

  // ---------------------------------------------------------------------
  // crypto-js compatible layer (backed by CommonCrypto through the bridge)
  // ---------------------------------------------------------------------

  function concatBytes() {
    var total = 0;
    var parts = [];
    for (var i = 0; i < arguments.length; i += 1) {
      var part = toUint8Array(arguments[i]);
      parts.push(part);
      total += part.length;
    }
    var out = new Uint8Array(total);
    var offset = 0;
    parts.forEach(function (part) {
      out.set(part, offset);
      offset += part.length;
    });
    return out;
  }

  function randomBytes(count) {
    return base64ToBytes(native.randomBytesBase64(Math.max(0, Math.min(1048576, Number(count) || 0))));
  }

  function nativeHash(algorithm, bytes) {
    var hex = native.hashBytes(String(algorithm).toLowerCase(), bytesToBase64(bytes));
    if (!hex) throw new Error('MusicFree 运行时无法计算 ' + algorithm + ' 摘要');
    return hexToBytes(String(hex));
  }

  function nativeHmac(algorithm, keyBytes, dataBytes) {
    var hex = native.hmacBytes(String(algorithm).toLowerCase(), bytesToBase64(keyBytes), bytesToBase64(dataBytes));
    if (!hex) throw new Error('MusicFree 运行时无法计算 ' + algorithm + ' HMAC');
    return hexToBytes(String(hex));
  }

  function WordArray(bytes, sigBytes) {
    var source;
    if (bytes === undefined || bytes === null) source = new Uint8Array(0);
    else if (bytes instanceof WordArray) source = bytes._bytes.slice();
    else if (typeof bytes === 'string') source = utf8Encode(bytes);
    else source = toUint8Array(bytes);
    var length = sigBytes === undefined ? source.length : Math.max(0, Math.min(Number(sigBytes) || 0, source.length));
    this._bytes = new Uint8Array(source.subarray(0, length));
    this.sigBytes = length;
  }

  WordArray.create = function (bytes, sigBytes) {
    return new WordArray(bytes, sigBytes);
  };

  WordArray.random = function (count) {
    return new WordArray(randomBytes(count));
  };

  var EncUtf8 = {
    stringify: function (wordArray) { return utf8Decode(toUint8Array(wordArray)); },
    parse: function (text) { return new WordArray(utf8Encode(String(text))); }
  };
  var EncLatin1 = {
    stringify: function (wordArray) { return encodeBytesToString(wordArray, 'latin1'); },
    parse: function (text) {
      var value = String(text);
      var bytes = new Uint8Array(value.length);
      for (var i = 0; i < value.length; i += 1) bytes[i] = value.charCodeAt(i) & 0xff;
      return new WordArray(bytes);
    }
  };
  var EncHex = {
    stringify: function (wordArray) { return bytesToHex(toUint8Array(wordArray)); },
    parse: function (text) { return new WordArray(hexToBytes(text)); }
  };
  var EncBase64 = {
    stringify: function (wordArray) { return bytesToBase64(toUint8Array(wordArray)); },
    parse: function (text) { return new WordArray(base64ToBytes(text)); }
  };
  var EncBase64url = {
    stringify: function (wordArray) {
      return bytesToBase64(toUint8Array(wordArray)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    },
    parse: function (text) {
      var value = String(text).replace(/-/g, '+').replace(/_/g, '/');
      while (value.length % 4 !== 0) value += '=';
      return new WordArray(base64ToBytes(value));
    }
  };

  function resolveEncoder(encoder) {
    if (!encoder) return EncHex;
    if (typeof encoder === 'object' && typeof encoder.stringify === 'function') return encoder;
    return EncHex;
  }

  WordArray.prototype.toString = function (encoder) {
    if (encoder && typeof encoder.stringify === 'function') return encoder.stringify(this);
    return bytesToHex(this._bytes);
  };

  WordArray.prototype.concat = function (other) {
    var source = other instanceof WordArray ? other._bytes : toUint8Array(other);
    var limit = other instanceof WordArray ? other.sigBytes : source.length;
    this._bytes = concatBytes(this._bytes, source.subarray(0, limit));
    this.sigBytes = this._bytes.length;
    return this;
  };

  WordArray.prototype.clone = function () {
    return new WordArray(this._bytes);
  };

  WordArray.prototype.clamp = function () {
    this._bytes = this._bytes.subarray(0, this.sigBytes);
    return this;
  };

  Object.defineProperty(WordArray.prototype, 'words', {
    get: function () {
      var words = [];
      for (var i = 0; i < this._bytes.length; i += 1) {
        words[i >>> 2] = (words[i >>> 2] || 0) | (this._bytes[i] << (24 - (i % 4) * 8));
      }
      return words;
    },
    configurable: true
  });

  function wordArrayFromWords(words) {
    var bytes = new Uint8Array((words ? words.length : 0) * 4);
    for (var i = 0; i < bytes.length; i += 1) {
      bytes[i] = ((words ? words[i >>> 2] : 0) || 0) >>> (24 - (i % 4) * 8) & 0xff;
    }
    return new WordArray(bytes);
  }

  function makeCryptoHasher(algorithm, initialChunks) {
    var chunks = initialChunks ? initialChunks.slice() : [];
    return {
      init: function () { chunks = []; return this; },
      reset: function () { chunks = []; return this; },
      update: function (message) { chunks.push(toUint8Array(message)); return this; },
      finalize: function (message) {
        if (message !== undefined) this.update(message);
        var bytes = concatBytes.apply(null, chunks);
        chunks = [];
        return new WordArray(nativeHash(algorithm, bytes));
      },
      clone: function () { return makeCryptoHasher(algorithm, chunks); }
    };
  }

  function makeCryptoHmacHasher(algorithm) {
    var chunks = [];
    var currentKey = new Uint8Array(0);
    var self = {
      init: function () { return this; },
      reset: function () { chunks = []; return this; },
      update: function (message) { chunks.push(toUint8Array(message)); return this; },
      finalize: function (message) {
        if (message !== undefined) this.update(message);
        var bytes = concatBytes.apply(null, chunks);
        chunks = [];
        return new WordArray(nativeHmac(algorithm, currentKey, bytes));
      }
    };
    var originalInit = self.init;
    self.init = function (key) {
      if (key !== undefined) currentKey = toUint8Array(key);
      return originalInit.call(this);
    };
    return self;
  }

  var ModeCBC = { name: 'CBC' };
  var ModeECB = { name: 'ECB' };
  var ModeCFB = { name: 'CFB' };
  var ModeOFB = { name: 'OFB' };
  var ModeCTR = { name: 'CTR' };
  var PadPkcs7 = { name: 'Pkcs7' };
  var PadNoPadding = { name: 'NoPadding' };

  function readCipherOptions(config) {
    var options = config || {};
    var modeName = 'CBC';
    if (options.mode) modeName = String(options.mode.name || options.mode).toUpperCase();
    if (modeName !== 'CBC' && modeName !== 'ECB') {
      throw new Error('MusicFree 运行时只支持 AES-CBC 与 AES-ECB 模式（收到 ' + modeName + '）');
    }
    var paddingName = 'Pkcs7';
    if (options.padding) paddingName = String(options.padding.name || options.padding);
    var padding = true;
    if (paddingName.toLowerCase() === 'nopadding') padding = false;
    else if (paddingName.toLowerCase() !== 'pkcs7') {
      throw new Error('MusicFree 运行时只支持 Pkcs7 与 NoPadding 填充（收到 ' + paddingName + '）');
    }
    return { mode: modeName, padding: padding };
  }

  function aesEncryptNative(messageBytes, keyBytes, ivBytes, options) {
    var encoded = native.aesEncryptBytes(
      bytesToBase64(messageBytes),
      bytesToBase64(keyBytes),
      bytesToBase64(ivBytes || new Uint8Array(0)),
      options.mode,
      options.padding
    );
    if (!encoded) throw new Error('AES 加密失败');
    return base64ToBytes(encoded);
  }

  function aesDecryptNative(cipherBytes, keyBytes, ivBytes, options) {
    var encoded = native.aesDecryptBytes(
      bytesToBase64(cipherBytes),
      bytesToBase64(keyBytes),
      bytesToBase64(ivBytes || new Uint8Array(0)),
      options.mode,
      options.padding
    );
    if (encoded === null || encoded === undefined) throw new Error('AES 解密失败');
    return base64ToBytes(encoded);
  }

  function deriveOpenSSLKey(passwordBytes, saltBytes) {
    var keyLength = 32;
    var ivLength = 16;
    var derived = new Uint8Array(0);
    var previous = new Uint8Array(0);
    while (derived.length < keyLength + ivLength) {
      previous = nativeHash('md5', concatBytes(previous, passwordBytes, saltBytes));
      derived = concatBytes(derived, previous);
    }
    return {
      key: derived.subarray(0, keyLength),
      iv: derived.subarray(keyLength, keyLength + ivLength)
    };
  }

  function cipherParams(ciphertext, extras) {
    var params = {
      ciphertext: ciphertext,
      key: undefined,
      iv: undefined,
      algorithm: undefined,
      mode: undefined,
      padding: undefined,
      blockSize: 4,
      formatter: undefined,
      _openSSL: null
    };
    if (extras) Object.keys(extras).forEach(function (key) { params[key] = extras[key]; });
    params.toString = function (encoder) {
      if (params._openSSL) return resolveEncoder(encoder || EncBase64).stringify(new WordArray(params._openSSL));
      return resolveEncoder(encoder || EncBase64).stringify(ciphertext);
    };
    params.clone = function () {
      return cipherParams(new WordArray(ciphertext._bytes), { _openSSL: params._openSSL });
    };
    return params;
  }

  var CryptoJS = {
    MD5: function (message) { return new WordArray(nativeHash('md5', toUint8Array(message))); },
    SHA1: function (message) { return new WordArray(nativeHash('sha1', toUint8Array(message))); },
    SHA224: function (message) { return new WordArray(nativeHash('sha224', toUint8Array(message))); },
    SHA256: function (message) { return new WordArray(nativeHash('sha256', toUint8Array(message))); },
    SHA384: function (message) { return new WordArray(nativeHash('sha384', toUint8Array(message))); },
    SHA512: function (message) { return new WordArray(nativeHash('sha512', toUint8Array(message))); },
    HmacMD5: function (message, key) { return new WordArray(nativeHmac('md5', toUint8Array(key), toUint8Array(message))); },
    HmacSHA1: function (message, key) { return new WordArray(nativeHmac('sha1', toUint8Array(key), toUint8Array(message))); },
    HmacSHA256: function (message, key) { return new WordArray(nativeHmac('sha256', toUint8Array(key), toUint8Array(message))); },
    HmacSHA512: function (message, key) { return new WordArray(nativeHmac('sha512', toUint8Array(key), toUint8Array(message))); },
    enc: {
      Utf8: EncUtf8,
      Latin1: EncLatin1,
      Hex: EncHex,
      Base64: EncBase64,
      Base64url: EncBase64url
    },
    mode: { CBC: ModeCBC, ECB: ModeECB, CFB: ModeCFB, OFB: ModeOFB, CTR: ModeCTR },
    pad: { Pkcs7: PadPkcs7, NoPadding: PadNoPadding },
    lib: {
      WordArray: WordArray,
      CipherParams: cipherParams
    },
    algo: {},
    AES: {
      encrypt: function (message, key, config) {
        var options = readCipherOptions(config);
        var messageBytes = toUint8Array(message);
        var iv = config && config.iv ? toUint8Array(config.iv) : new Uint8Array(0);
        if (typeof key === 'string') {
          var salt = config && config.salt ? toUint8Array(config.salt) : randomBytes(8);
          var derived = deriveOpenSSLKey(utf8Encode(key), salt);
          var envelope = aesEncryptNative(messageBytes, derived.key, derived.iv, options);
          var openSSLBytes = concatBytes(utf8Encode('Salted__'), salt, envelope);
          return cipherParams(new WordArray(envelope), { key: new WordArray(derived.key), iv: new WordArray(derived.iv), _openSSL: openSSLBytes });
        }
        var keyBytes = key instanceof WordArray ? key._bytes : toUint8Array(key);
        var ciphertext = aesEncryptNative(messageBytes, keyBytes, iv, options);
        return cipherParams(new WordArray(ciphertext), {
          key: key instanceof WordArray ? key.clone() : new WordArray(keyBytes),
          iv: config && config.iv ? (config.iv instanceof WordArray ? config.iv.clone() : new WordArray(iv)) : undefined
        });
      },
      decrypt: function (cipher, key, config) {
        var options = readCipherOptions(config);
        var cipherBytes;
        var passedOpenSSL = null;
        if (typeof cipher === 'string') {
          cipherBytes = base64ToBytes(cipher);
        } else if (cipher && cipher._openSSL) {
          cipherBytes = toUint8Array(cipher.ciphertext);
          passedOpenSSL = cipher._openSSL;
        } else if (cipher && cipher.ciphertext) {
          cipherBytes = toUint8Array(cipher.ciphertext);
        } else {
          cipherBytes = toUint8Array(cipher);
        }
        var envelope = cipherBytes;
        if (passedOpenSSL) envelope = toUint8Array(passedOpenSSL);
        var hasSalted = envelope.length >= 16 && utf8Decode(envelope.subarray(0, 8)) === 'Salted__';
        if (typeof key === 'string' && hasSalted) {
          var salt = envelope.subarray(8, 16);
          var body = envelope.subarray(16);
          var derived = deriveOpenSSLKey(utf8Encode(key), salt);
          var plain = aesDecryptNative(body, derived.key, derived.iv, options);
          return new WordArray(plain);
        }
        var keyBytes = key instanceof WordArray ? key._bytes : toUint8Array(key);
        var iv = config && config.iv ? toUint8Array(config.iv) : new Uint8Array(0);
        var decrypted = aesDecryptNative(cipherBytes, keyBytes, iv, options);
        return new WordArray(decrypted);
      }
    }
  };

  ['MD5', 'SHA1', 'SHA224', 'SHA256', 'SHA384', 'SHA512'].forEach(function (name) {
    CryptoJS.algo[name] = {
      create: function () { return makeCryptoHasher(name.toLowerCase()); }
    };
  });
  ['MD5', 'SHA1', 'SHA256', 'SHA512'].forEach(function (name) {
    CryptoJS.algo['Hmac' + name] = {
      create: function () { return makeCryptoHmacHasher(name.toLowerCase()); }
    };
  });

  CryptoJS.lib.WordArray = WordArray;
  CryptoJS.WordArray = WordArray;
  CryptoJS.enc = CryptoJS.enc;
  CryptoJS.format = {
    OpenSSL: {
      parse: function (text) { return { ciphertext: new WordArray(base64ToBytes(text)) }; },
      stringify: function (params) { return params.toString(EncBase64); }
    }
  };

  // Node-style crypto helpers. These are not part of MusicFree's documented
  // built-ins but cost little and help bundled/legacy plugin code.
  var nodeCrypto = (function () {
    function normalizeAlgorithm(name) {
      var value = String(name || '').toLowerCase().replace(/[-_]/g, '');
      if (value === 'md5' || value === 'sha1' || value === 'sha224' || value === 'sha256' || value === 'sha384' || value === 'sha512') {
        return value;
      }
      throw new Error('MusicFree 运行时不支持摘要算法 ' + name);
    }
    function createHash(algorithm) {
      var alg = normalizeAlgorithm(algorithm);
      var chunks = [];
      return {
        update: function (data, encoding) {
          chunks.push(typeof data === 'string' ? decodeStringToBytes(data, encoding) : toUint8Array(data));
          return this;
        },
        digest: function (encoding) {
          var result = nativeHash(alg, concatBytes.apply(null, chunks));
          if (!encoding) return BufferCtor.from(result);
          return encodeBytesToString(result, encoding);
        }
      };
    }
    function createHmac(algorithm, key) {
      var alg = normalizeAlgorithm(algorithm);
      var keyBytes = typeof key === 'string' ? utf8Encode(key) : toUint8Array(key);
      var chunks = [];
      return {
        update: function (data, encoding) {
          chunks.push(typeof data === 'string' ? decodeStringToBytes(data, encoding) : toUint8Array(data));
          return this;
        },
        digest: function (encoding) {
          var result = nativeHmac(alg, keyBytes, concatBytes.apply(null, chunks));
          if (!encoding) return BufferCtor.from(result);
          return encodeBytesToString(result, encoding);
        }
      };
    }
    return {
      createHash: createHash,
      createHmac: createHmac,
      randomBytes: function (size) { return asBuffer(randomBytes(size)); },
      randomFillSync: function (buffer) {
        var bytes = randomBytes(buffer.length || buffer.byteLength || 0);
        var target = toUint8Array(buffer);
        target.set(bytes.subarray(0, target.length));
        return buffer;
      },
      timingSafeEqual: function (a, b) {
        var left = toUint8Array(a);
        var right = toUint8Array(b);
        if (left.length !== right.length) return false;
        var diff = 0;
        for (var i = 0; i < left.length; i += 1) diff |= left[i] ^ right[i];
        return diff === 0;
      },
      webcrypto: {
        getRandomValues: function (array) {
          var bytes = randomBytes(array.byteLength || array.length || 0);
          var target = toUint8Array(array);
          target.set(bytes.subarray(0, target.length));
          return array;
        }
      }
    };
  })();

  // ---------------------------------------------------------------------
  // big-integer compatible wrapper around native BigInt
  // ---------------------------------------------------------------------

  var bigIntegerModule = (function () {
    if (typeof BigInt !== 'function') return null;
    var B = BigInt;

    function parseWithRadix(text, radix) {
      var source = String(text).trim();
      var negative = false;
      if (source.charAt(0) === '-') { negative = true; source = source.slice(1); }
      if (source.charAt(0) === '+') source = source.slice(1);
      var base = Number(radix) || 10;
      if (base === 16 && /^0x/i.test(source)) source = source.slice(2);
      if (base === 2 && /^0b/i.test(source)) source = source.slice(2);
      var result = B(0);
      var bigBase = B(base);
      var digits = '0123456789abcdefghijklmnopqrstuvwxyz';
      for (var i = 0; i < source.length; i += 1) {
        var digit = digits.indexOf(source.charAt(i).toLowerCase());
        if (digit === -1) throw new Error('无法解析的大整数：' + text);
        result = result * bigBase + B(digit);
      }
      return negative ? -result : result;
    }

    function toBig(value, radix) {
      if (value && value._v !== undefined && value.constructor === BigNumber) return value._v;
      if (typeof value === 'bigint') return value;
      if (typeof value === 'number') {
        if (!isFinite(value)) throw new Error('无法解析的大整数：' + value);
        return B(Math.trunc(value));
      }
      if (typeof value === 'string') {
        if (!value.trim()) return B(0);
        return parseWithRadix(value, radix === undefined ? 10 : radix);
      }
      if (value instanceof WordArray) {
        return parseWithRadix(bytesToHex(value._bytes), 16);
      }
      if (value instanceof Uint8Array || value instanceof ArrayBuffer) {
        return parseWithRadix(bytesToHex(toUint8Array(value)), 16);
      }
      if (value && value._v !== undefined) return value._v;
      return B(value);
    }

    function BigNumber(value, radix) {
      if (!(this instanceof BigNumber)) return new BigNumber(value, radix);
      this._v = toBig(value, radix);
    }

    function wrap(value) { return new BigNumber(value); }

    BigNumber.prototype.add = function (other) { return wrap(this._v + toBig(other)); };
    BigNumber.prototype.plus = BigNumber.prototype.add;
    BigNumber.prototype.subtract = function (other) { return wrap(this._v - toBig(other)); };
    BigNumber.prototype.minus = BigNumber.prototype.subtract;
    BigNumber.prototype.multiply = function (other) { return wrap(this._v * toBig(other)); };
    BigNumber.prototype.times = BigNumber.prototype.multiply;
    BigNumber.prototype.divide = function (other) {
      var divisor = toBig(other);
      if (divisor === B(0)) throw new Error('除数不能为 0');
      return wrap(this._v / divisor);
    };
    BigNumber.prototype.over = BigNumber.prototype.divide;
    BigNumber.prototype.remainder = function (other) { return wrap(this._v % toBig(other)); };
    BigNumber.prototype.mod = function (other) {
      var divisor = toBig(other);
      var result = this._v % divisor;
      if (result !== B(0) && ((result < B(0)) !== (divisor < B(0)))) result += divisor;
      return wrap(result);
    };
    BigNumber.prototype.pow = function (exponent) {
      var value = toBig(exponent);
      if (value < B(0)) throw new Error('指数不能为负数');
      return wrap(this._v ** value);
    };
    BigNumber.prototype.modPow = function (exponent, modulus) {
      var exp = toBig(exponent);
      var mod = toBig(modulus);
      if (exp < B(0)) throw new Error('指数不能为负数');
      if (mod === B(0)) throw new Error('模数不能为 0');
      var base = this._v % mod;
      if (base < B(0)) base += mod;
      var result = B(1) % mod;
      while (exp > B(0)) {
        if ((exp & B(1)) === B(1)) result = (result * base) % mod;
        exp >>= B(1);
        base = (base * base) % mod;
      }
      return wrap(result);
    };
    BigNumber.prototype.modInv = function (modulus) {
      var mod = toBig(modulus);
      var a = this.mod(mod)._v;
      var b = mod;
      var x0 = B(0);
      var x1 = B(1);
      while (b !== B(0)) {
        var quotient = a / b;
        var nextA = a - quotient * b;
        a = b;
        b = nextA;
        var nextX = x0 - quotient * x1;
        x0 = x1;
        x1 = nextX;
      }
      if (a !== B(1)) throw new Error('该数没有模逆元');
      x0 %= mod;
      if (x0 < B(0)) x0 += mod;
      return wrap(x0);
    };
    BigNumber.prototype.negate = function () { return wrap(-this._v); };
    BigNumber.prototype.abs = function () { return wrap(this._v < B(0) ? -this._v : this._v); };
    BigNumber.prototype.compare = function (other) {
      var value = toBig(other);
      return this._v < value ? -1 : (this._v > value ? 1 : 0);
    };
    BigNumber.prototype.compareTo = BigNumber.prototype.compare;
    BigNumber.prototype.compareAbs = function (other) {
      var left = this._v < B(0) ? -this._v : this._v;
      var right = toBig(other);
      if (right < B(0)) right = -right;
      return left < right ? -1 : (left > right ? 1 : 0);
    };
    BigNumber.prototype.equals = function (other) { return this._v === toBig(other); };
    BigNumber.prototype.eq = BigNumber.prototype.equals;
    BigNumber.prototype.greater = function (other) { return this._v > toBig(other); };
    BigNumber.prototype.gt = BigNumber.prototype.greater;
    BigNumber.prototype.greaterOrEquals = function (other) { return this._v >= toBig(other); };
    BigNumber.prototype.geq = BigNumber.prototype.greaterOrEquals;
    BigNumber.prototype.lesser = function (other) { return this._v < toBig(other); };
    BigNumber.prototype.lt = BigNumber.prototype.lesser;
    BigNumber.prototype.lesserOrEquals = function (other) { return this._v <= toBig(other); };
    BigNumber.prototype.leq = BigNumber.prototype.lesserOrEquals;
    BigNumber.prototype.isEven = function () { return this._v % B(2) === B(0); };
    BigNumber.prototype.isOdd = function () { return !this.isEven(); };
    BigNumber.prototype.isZero = function () { return this._v === B(0); };
    BigNumber.prototype.isNegative = function () { return this._v < B(0); };
    BigNumber.prototype.isPositive = function () { return this._v > B(0); };
    BigNumber.prototype.shiftLeft = function (amount) { return wrap(this._v << B(Number(amount) || 0)); };
    BigNumber.prototype.shiftRight = function (amount) { return wrap(this._v >> B(Number(amount) || 0)); };
    BigNumber.prototype.bitLength = function () {
      var value = this._v < B(0) ? -this._v : this._v;
      return value === B(0) ? 0 : value.toString(2).length;
    };
    BigNumber.prototype.toJSNumber = function () { return Number(this._v); };
    BigNumber.prototype.toString = function (radix) { return this._v.toString(Number(radix) || 10); };
    BigNumber.prototype.valueOf = function () { return Number(this._v); };
    BigNumber.prototype.toJSON = function () { return this.toString(10); };
    BigNumber.prototype.clone = function () { return wrap(this._v); };

    function bigInt(value, radix) {
      if (value instanceof BigNumber) return value.clone();
      return new BigNumber(value, radix);
    }
    bigInt.zero = bigInt(0);
    bigInt.one = bigInt(1);
    bigInt.max = function (left, right) { return toBig(left) >= toBig(right) ? bigInt(left) : bigInt(right); };
    bigInt.min = function (left, right) { return toBig(left) <= toBig(right) ? bigInt(left) : bigInt(right); };
    bigInt.isInstance = function (value) { return value instanceof BigNumber; };
    return bigInt;
  })();

  // ---------------------------------------------------------------------
  // dayjs (common core API)
  // ---------------------------------------------------------------------

  var dayjs = (function () {
    var MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    var MONTHS_SHORT = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    var DAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
    var DAYS_SHORT = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    var DAYS_MIN = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];

    function isDayjs(value) {
      return value instanceof Dayjs;
    }

    function parseInput(input) {
      if (input === undefined || input === null) return new Date();
      if (input instanceof Dayjs) return new Date(input._d.getTime());
      if (input instanceof Date) return new Date(input.getTime());
      if (typeof input === 'number') return new Date(input);
      var text = String(input).trim();
      var match = /^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{1,2})(?::(\d{1,2})(?:\.(\d{1,3}))?)?)?$/.exec(text);
      if (match) {
        var millis = match[7] ? Number((match[7] + '00').slice(0, 3)) : 0;
        return new Date(
          Number(match[1]),
          Number(match[2]) - 1,
          Number(match[3]),
          Number(match[4] || 0),
          Number(match[5] || 0),
          Number(match[6] || 0),
          millis
        );
      }
      return new Date(text);
    }

    function Dayjs(date) {
      this._d = date instanceof Date ? date : new Date(date);
      this._valid = !isNaN(this._d.getTime());
    }

    function normalizeUnit(unit) {
      var value = String(unit || '').toLowerCase();
      if (value === 'y' || value === 'year' || value === 'years') return 'year';
      if (value === 'M' || value === 'month' || value === 'months') return 'month';
      if (value === 'w' || value === 'week' || value === 'weeks') return 'week';
      if (value === 'd' || value === 'day' || value === 'days') return 'day';
      if (value === 'h' || value === 'hour' || value === 'hours') return 'hour';
      if (value === 'm' || value === 'minute' || value === 'minutes') return 'minute';
      if (value === 's' || value === 'second' || value === 'seconds') return 'second';
      if (value === 'ms' || value === 'millisecond' || value === 'milliseconds') return 'millisecond';
      return null;
    }

    function cloneWith(date) { return new Dayjs(new Date(date.getTime())); }

    Dayjs.prototype.isValid = function () { return this._valid; };
    Dayjs.prototype.valueOf = function () { return this._d.getTime(); };
    Dayjs.prototype.unix = function () { return Math.floor(this._d.getTime() / 1000); };
    Dayjs.prototype.toDate = function () { return new Date(this._d.getTime()); };
    Dayjs.prototype.toISOString = function () { return this._d.toISOString(); };
    Dayjs.prototype.toJSON = function () { return this._valid ? this._d.toJSON() : null; };
    Dayjs.prototype.toString = function () { return this._d.toString(); };
    Dayjs.prototype.clone = function () { return cloneWith(this._d); };
    Dayjs.prototype.year = function () { return this._d.getFullYear(); };
    Dayjs.prototype.month = function () { return this._d.getMonth(); };
    Dayjs.prototype.date = function () { return this._d.getDate(); };
    Dayjs.prototype.day = function () { return this._d.getDay(); };
    Dayjs.prototype.hour = function () { return this._d.getHours(); };
    Dayjs.prototype.minute = function () { return this._d.getMinutes(); };
    Dayjs.prototype.second = function () { return this._d.getSeconds(); };
    Dayjs.prototype.millisecond = function () { return this._d.getMilliseconds(); };
    Dayjs.prototype.daysInMonth = function () { return new Date(this._d.getFullYear(), this._d.getMonth() + 1, 0).getDate(); };
    Dayjs.prototype.get = function (unit) {
      var key = normalizeUnit(unit);
      if (key === 'year') return this.year();
      if (key === 'month') return this.month();
      if (key === 'date' || key === 'day') return this.date();
      if (key === 'hour') return this.hour();
      if (key === 'minute') return this.minute();
      if (key === 'second') return this.second();
      if (key === 'millisecond') return this.millisecond();
      return NaN;
    };
    Dayjs.prototype.set = function (unit, value) {
      var key = normalizeUnit(unit);
      var date = new Date(this._d.getTime());
      if (key === 'year') date.setFullYear(value);
      else if (key === 'month') date.setMonth(value);
      else if (key === 'date') date.setDate(value);
      else if (key === 'hour') date.setHours(value);
      else if (key === 'minute') date.setMinutes(value);
      else if (key === 'second') date.setSeconds(value);
      else if (key === 'millisecond') date.setMilliseconds(value);
      return cloneWith(date);
    };

    Dayjs.prototype.add = function (amount, unit) {
      var key = normalizeUnit(unit);
      var value = Number(amount) || 0;
      var date = new Date(this._d.getTime());
      if (key === 'year') {
        var targetYear = date.getFullYear() + value;
        var month = date.getMonth();
        var day = date.getDate();
        date.setDate(1);
        date.setFullYear(targetYear);
        date.setMonth(month);
        date.setDate(Math.min(day, new Date(date.getFullYear(), month + 1, 0).getDate()));
      } else if (key === 'month') {
        var totalMonths = date.getMonth() + value;
        var targetYear2 = date.getFullYear() + Math.floor(totalMonths / 12);
        var targetMonth = ((totalMonths % 12) + 12) % 12;
        var targetDay = date.getDate();
        date.setDate(1);
        date.setFullYear(targetYear2);
        date.setMonth(targetMonth);
        date.setDate(Math.min(targetDay, new Date(targetYear2, targetMonth + 1, 0).getDate()));
      } else if (key === 'week') date.setDate(date.getDate() + value * 7);
      else if (key === 'day') date.setDate(date.getDate() + value);
      else if (key === 'hour') date.setHours(date.getHours() + value);
      else if (key === 'minute') date.setMinutes(date.getMinutes() + value);
      else if (key === 'second') date.setSeconds(date.getSeconds() + value);
      else if (key === 'millisecond') date.setMilliseconds(date.getMilliseconds() + value);
      return cloneWith(date);
    };
    Dayjs.prototype.subtract = function (amount, unit) { return this.add(-(Number(amount) || 0), unit); };

    Dayjs.prototype.startOf = function (unit) {
      var key = normalizeUnit(unit) || 'day';
      var date = new Date(this._d.getTime());
      if (key === 'year') {
        date.setMonth(0, 1);
        date.setHours(0, 0, 0, 0);
      } else if (key === 'month') {
        date.setDate(1);
        date.setHours(0, 0, 0, 0);
      } else if (key === 'week') {
        date.setDate(date.getDate() - date.getDay());
        date.setHours(0, 0, 0, 0);
      } else if (key === 'day') {
        date.setHours(0, 0, 0, 0);
      } else if (key === 'hour') {
        date.setMinutes(0, 0, 0);
      } else if (key === 'minute') {
        date.setSeconds(0, 0);
      } else if (key === 'second') {
        date.setMilliseconds(0);
      }
      return cloneWith(date);
    };
    Dayjs.prototype.endOf = function (unit) {
      var key = normalizeUnit(unit);
      var started = this.startOf(unit).add(1, key || 'day');
      return cloneWith(new Date(started.valueOf() - 1));
    };

    Dayjs.prototype.diff = function (other, unit, float) {
      var that = other instanceof Dayjs ? other : dayjs(other);
      var left = this.valueOf();
      var right = that.valueOf();
      var ms = left - right;
      var key = normalizeUnit(unit) || 'millisecond';
      if (key === 'year') return ms / (365.25 * 86400000);
      if (key === 'month') return ms / (30.436875 * 86400000);
      if (key === 'week') return ms / (7 * 86400000);
      if (key === 'day') return ms / 86400000;
      if (key === 'hour') return ms / 3600000;
      if (key === 'minute') return ms / 60000;
      if (key === 'second') return ms / 1000;
      return ms;
    };

    Dayjs.prototype.isBefore = function (other, unit) {
      var that = other instanceof Dayjs ? other : dayjs(other);
      if (!unit) return this.valueOf() < that.valueOf();
      return this.startOf(unit).valueOf() < that.startOf(unit).valueOf();
    };
    Dayjs.prototype.isAfter = function (other, unit) {
      var that = other instanceof Dayjs ? other : dayjs(other);
      if (!unit) return this.valueOf() > that.valueOf();
      return this.startOf(unit).valueOf() > that.startOf(unit).valueOf();
    };
    Dayjs.prototype.isSame = function (other, unit) {
      var that = other instanceof Dayjs ? other : dayjs(other);
      if (!unit) return this.valueOf() === that.valueOf();
      return this.startOf(unit).valueOf() === that.startOf(unit).valueOf();
    };
    Dayjs.prototype.isSameOrBefore = function (other, unit) { return this.isBefore(other, unit) || this.isSame(other, unit); };
    Dayjs.prototype.isSameOrAfter = function (other, unit) { return this.isAfter(other, unit) || this.isSame(other, unit); };

    function pad(value, width) {
      var text = String(Math.abs(Math.trunc(value)));
      while (text.length < (width || 2)) text = '0' + text;
      return text;
    }

    function timezoneOffset(date) {
      var offset = -date.getTimezoneOffset();
      var sign = offset >= 0 ? '+' : '-';
      var absolute = Math.abs(offset);
      return sign + pad(Math.floor(absolute / 60)) + ':' + pad(absolute % 60);
    }

    Dayjs.prototype.format = function (template) {
      if (!this._valid) return 'Invalid Date';
      var date = this._d;
      var format = template === undefined ? 'YYYY-MM-DDTHH:mm:ssZ' : String(template);
      var pieces = [];
      var replacements = {
        YYYY: String(date.getFullYear()),
        YY: pad(date.getFullYear() % 100),
        MMMM: MONTHS[date.getMonth()],
        MMM: MONTHS_SHORT[date.getMonth()],
        MM: pad(date.getMonth() + 1),
        M: String(date.getMonth() + 1),
        DD: pad(date.getDate()),
        D: String(date.getDate()),
        dddd: DAYS[date.getDay()],
        ddd: DAYS_SHORT[date.getDay()],
        dd: DAYS_MIN[date.getDay()],
        d: String(date.getDay()),
        HH: pad(date.getHours()),
        H: String(date.getHours()),
        hh: pad(date.getHours() % 12 || 12),
        h: String(date.getHours() % 12 || 12),
        mm: pad(date.getMinutes()),
        m: String(date.getMinutes()),
        ss: pad(date.getSeconds()),
        s: String(date.getSeconds()),
        SSS: pad(date.getMilliseconds(), 3),
        A: date.getHours() < 12 ? 'AM' : 'PM',
        a: date.getHours() < 12 ? 'am' : 'pm',
        Z: timezoneOffset(date),
        ZZ: timezoneOffset(date).replace(':', '')
      };
      var tokenPattern = /\[([^\]]+)\]|YYYY|YY|MMMM|MMM|MM|M|DD|D|dddd|ddd|dd|d|HH|H|hh|h|mm|m|ss|s|SSS|A|a|ZZ|Z/g;
      return format.replace(tokenPattern, function (token, literal) {
        if (literal !== undefined) return literal;
        return hasOwn(replacements, token) ? replacements[token] : token;
      });
    };

    Dayjs.prototype.locale = function () { return this; };
    Dayjs.prototype.utc = function () { return this; };
    Dayjs.prototype.local = function () { return this; };
    Dayjs.prototype.toArray = function () {
      return [this.year(), this.month(), this.date(), this.hour(), this.minute(), this.second(), this.millisecond()];
    };
    Dayjs.prototype.toObject = function () {
      return {
        years: this.year(), months: this.month(), date: this.date(), hours: this.hour(),
        minutes: this.minute(), seconds: this.second(), milliseconds: this.millisecond()
      };
    };

    function dayjs(input) {
      if (isDayjs(input)) return input.clone();
      return new Dayjs(parseInput(input));
    }
    dayjs.unix = function (seconds) { return dayjs(Number(seconds) * 1000); };
    dayjs.isDayjs = isDayjs;
    dayjs.extend = function () { return dayjs; };
    dayjs.locale = function () { return dayjs; };
    dayjs.en = {};
    return dayjs;
  })();

  // ---------------------------------------------------------------------
  // Persistent per-plugin storage and the RN cookie compatibility stub
  // ---------------------------------------------------------------------

  var storageModule = (function () {
    var session = {};
    return {
      getItem: function (key) {
        var value = native.storageGet(String(key));
        return value === undefined || value === null ? null : String(value);
      },
      setItem: function (key, value) { native.storageSet(String(key), String(value)); },
      removeItem: function (key) { native.storageRemove(String(key)); },
      clear: function () { native.storageClear(); },
      session: {
        getItem: function (key) { return hasOwn(session, String(key)) ? session[String(key)] : null; },
        setItem: function (key, value) { session[String(key)] = String(value); },
        removeItem: function (key) { delete session[String(key)]; },
        clear: function () { session = {}; }
      }
    };
  })();

  var cookieStub = {
    get: function () { return Promise.resolve({}); },
    set: function () { return Promise.resolve(); },
    clearAll: function () { return Promise.resolve(); },
    flush: function () { return Promise.resolve(); }
  };

  // ---------------------------------------------------------------------
  // Minimal but functional cheerio-style HTML parser and selector engine
  // ---------------------------------------------------------------------

  var cheerioModule = (function () {
    var VOID_TAGS = {
      area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1,
      link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1
    };
    var RAW_TEXT_TAGS = { script: 1, style: 1, textarea: 1, title: 1 };

    function escapeText(value) {
      return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    }

    function escapeAttribute(value) {
      return String(value).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;');
    }

    function findTagEnd(text, from) {
      var quote = null;
      for (var i = from; i < text.length; i += 1) {
        var ch = text.charAt(i);
        if (quote) {
          if (ch === quote) quote = null;
        } else if (ch === '"' || ch === "'") {
          quote = ch;
        } else if (ch === '>') {
          return i;
        }
      }
      return -1;
    }

    function parseAttributes(text) {
      var attribs = {};
      var pattern = /([^\s=\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g;
      var match;
      while ((match = pattern.exec(text)) !== null) {
        var name = match[1].toLowerCase();
        var value = match[2] !== undefined ? match[2] : (match[3] !== undefined ? match[3] : (match[4] !== undefined ? match[4] : ''));
        if (!hasOwn(attribs, name)) attribs[name] = he.decode(value);
      }
      return attribs;
    }

    function appendText(stack, text) {
      if (!text) return;
      var parent = stack[stack.length - 1];
      parent.children.push({ type: 'text', data: he.decode(text), parent: parent });
    }

    function parseHTML(html) {
      var source = String(html === undefined || html === null ? '' : html);
      var root = { type: 'root', name: '#root', attribs: {}, children: [], parent: null };
      var stack = [root];
      var index = 0;
      while (index < source.length) {
        var lt = source.indexOf('<', index);
        if (lt === -1) {
          appendText(stack, source.slice(index));
          break;
        }
        if (lt > index) appendText(stack, source.slice(index, lt));
        if (source.substr(lt, 4) === '<!--') {
          var commentEnd = source.indexOf('-->', lt + 4);
          index = commentEnd === -1 ? source.length : commentEnd + 3;
          continue;
        }
        if (source.substr(lt, 9).toUpperCase() === '<![CDATA[') {
          var cdataEnd = source.indexOf(']]>', lt + 9);
          var cdataText = cdataEnd === -1 ? source.slice(lt + 9) : source.slice(lt + 9, cdataEnd);
          var cdataParent = stack[stack.length - 1];
          cdataParent.children.push({ type: 'text', data: cdataText, parent: cdataParent });
          index = cdataEnd === -1 ? source.length : cdataEnd + 3;
          continue;
        }
        if (source.substr(lt, 2) === '<!') {
          var declarationEnd = source.indexOf('>', lt + 2);
          index = declarationEnd === -1 ? source.length : declarationEnd + 1;
          continue;
        }
        var gt = findTagEnd(source, lt + 1);
        if (gt === -1) {
          appendText(stack, source.slice(lt));
          break;
        }
        var tagText = source.slice(lt, gt + 1);
        var closeMatch = /^<\s*\/([a-zA-Z][^\s>]*)\s*>$/.exec(tagText);
        if (closeMatch) {
          var closeName = closeMatch[1].toLowerCase();
          for (var s = stack.length - 1; s > 0; s -= 1) {
            if (stack[s].name === closeName) {
              stack.length = s;
              break;
            }
          }
          index = gt + 1;
          continue;
        }
        var openMatch = /^<\s*([a-zA-Z][^\s\/>]*)([\s\S]*?)\/?\s*>$/.exec(tagText);
        if (!openMatch) {
          appendText(stack, tagText);
          index = gt + 1;
          continue;
        }
        var tagName = openMatch[1].toLowerCase();
        var selfClosing = /\/\s*>$/.test(tagText) || VOID_TAGS[tagName] === 1;
        var node = {
          type: 'tag',
          name: tagName,
          attribs: parseAttributes(openMatch[2] || ''),
          children: [],
          parent: stack[stack.length - 1]
        };
        node.parent.children.push(node);
        index = gt + 1;
        if (RAW_TEXT_TAGS[tagName] === 1 && !selfClosing) {
          var lowerRest = source.toLowerCase();
          var closePos = lowerRest.indexOf('</' + tagName, index);
          if (closePos === -1) {
            if (index < source.length) {
              node.children.push({ type: 'text', data: source.slice(index), parent: node });
            }
            index = source.length;
          } else {
            var rawText = source.slice(index, closePos);
            if (rawText) node.children.push({ type: 'text', data: rawText, parent: node });
            var afterClose = source.indexOf('>', closePos);
            index = afterClose === -1 ? source.length : afterClose + 1;
          }
          continue;
        }
        if (!selfClosing) stack.push(node);
      }

      var order = 0;
      (function assignOrder(node) {
        node._order = order;
        order += 1;
        if (node.children) node.children.forEach(assignOrder);
      })(root);
      return root;
    }

    function isTag(node) { return node && node.type === 'tag'; }
    function isText(node) { return node && node.type === 'text'; }

    function nodeText(node) {
      if (!node) return '';
      if (isText(node)) return node.data || '';
      if (!node.children) return '';
      var out = '';
      node.children.forEach(function (child) {
        if (isText(child)) out += child.data || '';
        else if (isTag(child)) out += nodeText(child);
      });
      return out;
    }

    function serialize(node) {
      if (!node) return '';
      if (isText(node)) {
        if (node.parent && RAW_TEXT_TAGS[node.parent.name] === 1) return node.data || '';
        return escapeText(node.data || '');
      }
      if (node.type === 'root') {
        return (node.children || []).map(serialize).join('');
      }
      if (!isTag(node)) return '';
      var attrs = '';
      Object.keys(node.attribs || {}).forEach(function (key) {
        attrs += ' ' + key + '="' + escapeAttribute(node.attribs[key]) + '"';
      });
      var inner = (node.children || []).map(serialize).join('');
      if (VOID_TAGS[node.name] === 1) return '<' + node.name + attrs + '>';
      return '<' + node.name + attrs + '>' + inner + '</' + node.name + '>';
    }

    function collectDescendants(nodes) {
      var out = [];
      function visit(node) {
        if (!node || !node.children) return;
        node.children.forEach(function (child) {
          if (isTag(child)) out.push(child);
          visit(child);
        });
      }
      (nodes || []).forEach(visit);
      return out;
    }

    function elementChildren(node) {
      if (!node || !node.children) return [];
      return node.children.filter(isTag);
    }

    function siblingsOf(node) {
      if (!node || !node.parent) return [];
      return elementChildren(node.parent).filter(function (other) { return other !== node; });
    }

    function previousSiblings(node) {
      if (!node || !node.parent) return [];
      var siblings = elementChildren(node.parent);
      var index = siblings.indexOf(node);
      return index <= 0 ? [] : siblings.slice(0, index);
    }

    function nextSiblings(node) {
      if (!node || !node.parent) return [];
      var siblings = elementChildren(node.parent);
      var index = siblings.indexOf(node);
      return index === -1 ? [] : siblings.slice(index + 1);
    }

    function splitTopLevel(text, separator) {
      var parts = [];
      var depth = 0;
      var quote = null;
      var start = 0;
      for (var i = 0; i < text.length; i += 1) {
        var ch = text.charAt(i);
        if (quote) {
          if (ch === quote) quote = null;
        } else if (ch === '"' || ch === "'") {
          quote = ch;
        } else if (ch === '[' || ch === '(') {
          depth += 1;
        } else if (ch === ']' || ch === ')') {
          depth -= 1;
        } else if (ch === separator && depth === 0) {
          parts.push(text.slice(start, i));
          start = i + 1;
        }
      }
      parts.push(text.slice(start));
      return parts;
    }

    function readIdentifier(text, from) {
      var match = /^[A-Za-z0-9_\-\\]+/.exec(text.slice(from));
      return match ? match[0].replace(/\\/g, '') : '';
    }

    function parseCompound(text) {
      var compound = { tag: null, id: null, classes: [], attrs: [], pseudos: [], positions: [] };
      var i = 0;
      while (i < text.length) {
        var ch = text.charAt(i);
        if (ch === '#') {
          i += 1;
          var id = readIdentifier(text, i);
          compound.id = id;
          i += id.length;
        } else if (ch === '.') {
          i += 1;
          var className = readIdentifier(text, i);
          if (className) compound.classes.push(className);
          i += className.length;
        } else if (ch === '[') {
          var depth = 0;
          var quote = null;
          var end = i;
          for (; end < text.length; end += 1) {
            var c = text.charAt(end);
            if (quote) {
              if (c === quote) quote = null;
            } else if (c === '"' || c === "'") {
              quote = c;
            } else if (c === '[') {
              depth += 1;
            } else if (c === ']') {
              depth -= 1;
              if (depth === 0) break;
            }
          }
          var expression = text.slice(i + 1, end);
          var attrMatch = /^\s*([^\s~|^$*=\]]+)\s*(?:([~|^$*]?=)\s*(?:"([^"]*)"|'([^']*)'|(\S+)))?\s*$/.exec(expression);
          if (attrMatch) {
            compound.attrs.push({
              name: attrMatch[1].toLowerCase(),
              operator: attrMatch[2] || null,
              value: attrMatch[3] !== undefined ? attrMatch[3] : (attrMatch[4] !== undefined ? attrMatch[4] : (attrMatch[5] !== undefined ? attrMatch[5] : ''))
            });
          }
          i = end + 1;
        } else if (ch === ':') {
          i += 1;
          var pseudoName = readIdentifier(text, i).toLowerCase();
          i += pseudoName.length;
          var arg = null;
          if (text.charAt(i) === '(') {
            var parenDepth = 0;
            var pquote = null;
            var pstart = i;
            for (; i < text.length; i += 1) {
              var pc = text.charAt(i);
              if (pquote) {
                if (pc === pquote) pquote = null;
              } else if (pc === '"' || pc === "'") {
                pquote = pc;
              } else if (pc === '(') {
                parenDepth += 1;
              } else if (pc === ')') {
                parenDepth -= 1;
                if (parenDepth === 0) break;
              }
            }
            arg = text.slice(pstart + 1, i);
            i += 1;
          }
          var positional = pseudoName === 'first' || pseudoName === 'last' || pseudoName === 'eq' || pseudoName === 'lt' || pseudoName === 'gt';
          if (positional) compound.positions.push({ name: pseudoName, arg: arg });
          else compound.pseudos.push({ name: pseudoName, arg: arg });
        } else if (ch === '*') {
          compound.tag = '*';
          i += 1;
        } else {
          var tag = readIdentifier(text, i);
          if (!tag) { i += 1; continue; }
          compound.tag = tag.toLowerCase();
          i += tag.length;
        }
      }
      return compound;
    }

    function parseSelectorGroup(text) {
      var parts = [];
      var combinator = ' ';
      var i = 0;
      while (i < text.length) {
        while (i < text.length && /\s/.test(text.charAt(i))) i += 1;
        if (i >= text.length) break;
        var lead = text.charAt(i);
        if (lead === '>' || lead === '+' || lead === '~') {
          combinator = lead;
          i += 1;
          continue;
        }
        var start = i;
        var depth = 0;
        var quote = null;
        while (i < text.length) {
          var ch = text.charAt(i);
          if (quote) {
            if (ch === quote) quote = null;
            i += 1;
            continue;
          }
          if (ch === '"' || ch === "'") { quote = ch; i += 1; continue; }
          if (ch === '[' || ch === '(') depth += 1;
          if (ch === ']' || ch === ')') depth -= 1;
          if (depth === 0 && (/\s/.test(ch) || ch === '>' || ch === '+' || ch === '~')) break;
          i += 1;
        }
        var compoundText = text.slice(start, i);
        if (!compoundText) break;
        parts.push({
          compound: parseCompound(compoundText),
          combinator: parts.length === 0 ? ' ' : combinator
        });
        combinator = ' ';
      }
      return parts;
    }

    function parseSelector(selector) {
      return splitTopLevel(String(selector), ',').map(parseSelectorGroup).filter(function (group) {
        return group.length > 0;
      });
    }

    function classList(node) {
      var value = node.attribs && node.attribs['class'];
      return value ? String(value).trim().split(/\s+/) : [];
    }

    function matchAttribute(node, predicate) {
      var value = node.attribs ? node.attribs[predicate.name] : undefined;
      if (!predicate.operator) return value !== undefined;
      if (value === undefined) return false;
      var actual = String(value);
      var expected = predicate.value;
      if (predicate.operator === '=') return actual === expected;
      if (predicate.operator === '^=') return expected !== '' && actual.indexOf(expected) === 0;
      if (predicate.operator === '$=') return expected !== '' && actual.slice(-expected.length) === expected;
      if (predicate.operator === '*=') return expected !== '' && actual.indexOf(expected) !== -1;
      if (predicate.operator === '~=') return actual.split(/\s+/).indexOf(expected) !== -1;
      if (predicate.operator === '|=') return actual === expected || actual.indexOf(expected + '-') === 0;
      return false;
    }

    function matchPseudo(node, pseudo) {
      var name = pseudo.name;
      var arg = pseudo.arg;
      if (name === 'first-child' || name === 'last-child' || name === 'only-child' || name === 'nth-child' || name === 'nth-last-child') {
        var siblings = node.parent ? elementChildren(node.parent) : [node];
        var position = siblings.indexOf(node) + 1;
        var total = siblings.length;
        if (name === 'first-child') return position === 1;
        if (name === 'last-child') return position === total;
        if (name === 'only-child') return total === 1;
        var expression = String(arg || '').replace(/\s+/g, '').toLowerCase();
        if (expression === 'even') return position % 2 === 0;
        if (expression === 'odd') return position % 2 === 1;
        if (/^\d+$/.test(expression)) {
          var wanted = name === 'nth-last-child' ? total - position + 1 : position;
          return wanted === Number(expression);
        }
        var anb = /^([+-]?\d*)n([+-]\d+)?$/.exec(expression);
        if (anb) {
          var a = anb[1] === '' || anb[1] === '+' ? 1 : (anb[1] === '-' ? -1 : Number(anb[1]));
          var b = anb[2] ? Number(anb[2]) : 0;
          var target = name === 'nth-last-child' ? total - position + 1 : position;
          if (a === 0) return target === b;
          var n = (target - b) / a;
          return n >= 0 && Math.floor(n) === n;
        }
        return false;
      }
      if (name === 'empty') {
        return !node.children || node.children.length === 0;
      }
      if (name === 'parent') {
        return !!(node.children && node.children.length > 0);
      }
      if (name === 'contains') {
        var needle = String(arg || '');
        if ((needle.charAt(0) === '"' || needle.charAt(0) === "'") && needle.charAt(needle.length - 1) === needle.charAt(0)) {
          needle = needle.slice(1, -1);
        }
        return nodeText(node).indexOf(needle) !== -1;
      }
      if (name === 'not') {
        try { return !matchNodes(node, parseSelector(String(arg || ''))); } catch (e) { return true; }
      }
      if (name === 'has') {
        try {
          var inner = parseSelector(String(arg || ''));
          var descendants = collectDescendants([node]);
          return descendants.some(function (child) { return matchNodes(child, inner); });
        } catch (e) { return false; }
      }
      if (name === 'checked') return node.attribs && hasOwn(node.attribs, 'checked');
      if (name === 'disabled') return node.attribs && hasOwn(node.attribs, 'disabled');
      if (name === 'enabled') return node.attribs && !hasOwn(node.attribs, 'disabled');
      if (name === 'header') return /^h[1-6]$/.test(node.name);
      if (name === 'input') return node.name === 'input' || node.name === 'textarea' || node.name === 'select';
      if (name === 'button') return node.name === 'button';
      if (name === 'text') return node.name === 'input' && (!node.attribs || !node.attribs.type || node.attribs.type === 'text');
      if (name === 'root') return !node.parent || node.parent.type === 'root';
      return false;
    }

    function matchesCompound(node, compound) {
      if (!isTag(node)) return false;
      if (compound.tag && compound.tag !== '*' && node.name !== compound.tag) return false;
      if (compound.id && (!node.attribs || node.attribs.id !== compound.id)) return false;
      if (compound.classes.length) {
        var classes = classList(node);
        for (var i = 0; i < compound.classes.length; i += 1) {
          if (classes.indexOf(compound.classes[i]) === -1) return false;
        }
      }
      for (var j = 0; j < compound.attrs.length; j += 1) {
        if (!matchAttribute(node, compound.attrs[j])) return false;
      }
      for (var k = 0; k < compound.pseudos.length; k += 1) {
        if (!matchPseudo(node, compound.pseudos[k])) return false;
      }
      return true;
    }

    function applyPositions(nodes, positions) {
      if (!positions || positions.length === 0) return nodes;
      var current = nodes.slice();
      positions.forEach(function (position) {
        if (position.name === 'first') current = current.slice(0, 1);
        else if (position.name === 'last') current = current.slice(-1);
        else if (position.name === 'eq') {
          var index = Number(position.arg) || 0;
          if (index < 0) index = current.length + index;
          current = index >= 0 && index < current.length ? [current[index]] : [];
        } else if (position.name === 'lt') {
          var less = Number(position.arg) || 0;
          if (less < 0) less = current.length + less;
          current = current.slice(0, Math.max(0, less));
        } else if (position.name === 'gt') {
          var greater = Number(position.arg) || 0;
          if (greater < 0) greater = current.length + greater;
          current = current.slice(greater + 1);
        }
      });
      return current;
    }

    function matchesComplex(node, group, index) {
      if (!matchesCompound(node, group[index].compound)) return false;
      if (index === 0) return true;
      var combinator = group[index].combinator;
      if (combinator === '>') {
        return node.parent && isTag(node.parent) && matchesComplex(node.parent, group, index - 1);
      }
      if (combinator === ' ') {
        var ancestor = node.parent;
        while (ancestor && isTag(ancestor)) {
          if (matchesComplex(ancestor, group, index - 1)) return true;
          ancestor = ancestor.parent;
        }
        return false;
      }
      if (combinator === '+') {
        var previous = previousSiblings(node);
        return previous.length > 0 && matchesComplex(previous[previous.length - 1], group, index - 1);
      }
      if (combinator === '~') {
        var before = previousSiblings(node);
        for (var i = before.length - 1; i >= 0; i -= 1) {
          if (matchesComplex(before[i], group, index - 1)) return true;
        }
        return false;
      }
      return false;
    }

    function matchNodes(node, groups) {
      for (var i = 0; i < groups.length; i += 1) {
        var group = groups[i];
        if (group.length && matchesComplex(node, group, group.length - 1)) return true;
      }
      return false;
    }

    function sortByOrder(nodes) {
      var seen = [];
      var out = [];
      nodes.forEach(function (node) {
        if (node === null || node === undefined) return;
        if (seen.indexOf(node) !== -1) return;
        seen.push(node);
        out.push(node);
      });
      return out.sort(function (left, right) {
        var a = left && left._order !== undefined ? left._order : Number.MAX_SAFE_INTEGER;
        var b = right && right._order !== undefined ? right._order : Number.MAX_SAFE_INTEGER;
        if (a === b) return 0;
        return a - b;
      });
    }

    function queryWithin(contextNodes, selector) {
      var groups = parseSelector(selector);
      var results = [];
      groups.forEach(function (group) {
        var candidates = collectDescendants(contextNodes);
        var current = candidates.filter(function (node) { return matchesCompound(node, group[0].compound); });
        current = applyPositions(current, group[0].compound.positions);
        for (var p = 1; p < group.length; p += 1) {
          var combinator = group[p].combinator;
          var next = [];
          current.forEach(function (node) {
            var related;
            if (combinator === '>') related = elementChildren(node);
            else if (combinator === ' ') related = collectDescendants([node]);
            else if (combinator === '+') {
              var after = nextSiblings(node);
              related = after.length ? [after[0]] : [];
            } else {
              related = nextSiblings(node);
            }
            related.forEach(function (candidate) {
              if (matchesCompound(candidate, group[p].compound)) next.push(candidate);
            });
          });
          current = applyPositions(sortByOrder(next), group[p].compound.positions);
        }
        current.forEach(function (node) { results.push(node); });
      });
      return sortByOrder(results);
    }

    function fragmentNodes(html) {
      var fragmentRoot = parseHTML(html);
      return fragmentRoot.children.filter(isTag);
    }

    function parseContentNodes(content) {
      if (content === undefined || content === null) return [];
      if (content instanceof Cheerio) return content._nodes.filter(function (node) { return node && node.type; });
      if (Array.isArray(content)) {
        return content.filter(function (node) { return node && node.type; });
      }
      if (content && content.type) return [content];
      if (typeof content === 'string') {
        if (/^\s*</.test(content)) return fragmentNodes(content);
        return [{ type: 'text', data: content, parent: null }];
      }
      return [{ type: 'text', data: String(content), parent: null }];
    }

    function Cheerio(nodes) {
      this._nodes = (nodes || []).filter(function (value) { return value !== null && value !== undefined; });
      this.length = this._nodes.length;
      for (var i = 0; i < this._nodes.length; i += 1) this[i] = this._nodes[i];
    }

    function wrap(nodes) { return new Cheerio(nodes); }

    Cheerio.prototype.toArray = function () { return this._nodes.slice(); };
    Cheerio.prototype.get = function (index) {
      if (index === undefined) return this._nodes.slice();
      var i = Number(index);
      if (i < 0) i = this._nodes.length + i;
      return this._nodes[i];
    };
    Cheerio.prototype.each = function (callback) {
      for (var i = 0; i < this._nodes.length; i += 1) {
        callback.call(this._nodes[i], i, this._nodes[i]);
      }
      return this;
    };
    Cheerio.prototype.map = function (callback) {
      var out = [];
      for (var i = 0; i < this._nodes.length; i += 1) {
        var value = callback.call(this._nodes[i], i, this._nodes[i]);
        if (value === null || value === undefined) continue;
        if (value instanceof Cheerio) value._nodes.forEach(function (node) { out.push(node); });
        else out.push(value);
      }
      return wrap(out);
    };
    Cheerio.prototype.eq = function (index) {
      var i = Number(index);
      if (i < 0) i = this._nodes.length + i;
      return wrap(i >= 0 && i < this._nodes.length ? [this._nodes[i]] : []);
    };
    Cheerio.prototype.first = function () { return this.eq(0); };
    Cheerio.prototype.last = function () { return this.eq(-1); };
    Cheerio.prototype.slice = function (start, end) {
      return wrap(this._nodes.slice(start, end));
    };
    Cheerio.prototype.find = function (selector) {
      if (selector === undefined || selector === null) return wrap([]);
      if (typeof selector === 'string' && !(selector && selector.type) && !(selector instanceof Cheerio)) {
        var nodes = [];
        this._nodes.forEach(function (node) {
          queryWithin([node], selector).forEach(function (found) { nodes.push(found); });
        });
        return wrap(sortByOrder(nodes));
      }
      var wanted = parseContentNodes(selector);
      var results = [];
      this._nodes.forEach(function (node) {
        var descendants = collectDescendants([node]);
        descendants.forEach(function (descendant) {
          if (wanted.indexOf(descendant) !== -1) results.push(descendant);
        });
      });
      return wrap(sortByOrder(results));
    };
    Cheerio.prototype.filter = function (selector) {
      if (typeof selector === 'function') {
        var self = this;
        return wrap(this._nodes.filter(function (node, index) {
          return selector.call(node, index, node);
        }));
      }
      if (typeof selector === 'string') {
        var groups = parseSelector(selector);
        return wrap(this._nodes.filter(function (node) { return matchNodes(node, groups); }));
      }
      var wanted = parseContentNodes(selector);
      return wrap(this._nodes.filter(function (node) { return wanted.indexOf(node) !== -1; }));
    };
    Cheerio.prototype.not = function (selector) {
      if (typeof selector === 'function') {
        return wrap(this._nodes.filter(function (node, index) { return !selector.call(node, index, node); }));
      }
      var groups = typeof selector === 'string' ? parseSelector(selector) : null;
      var wanted = groups ? null : parseContentNodes(selector);
      return wrap(this._nodes.filter(function (node) {
        return groups ? !matchNodes(node, groups) : wanted.indexOf(node) === -1;
      }));
    };
    Cheerio.prototype.has = function (selector) {
      return wrap(this._nodes.filter(function (node) {
        return queryWithin([node], selector).length > 0;
      }));
    };
    Cheerio.prototype.is = function (selector) {
      var groups = typeof selector === 'string' ? parseSelector(selector) : null;
      for (var i = 0; i < this._nodes.length; i += 1) {
        if (groups) {
          if (matchNodes(this._nodes[i], groups)) return true;
        } else if (typeof selector === 'function') {
          if (selector.call(this._nodes[i], i, this._nodes[i])) return true;
        }
      }
      return false;
    };
    Cheerio.prototype.children = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { elementChildren(node).forEach(function (child) { nodes.push(child); }); });
      return selector ? wrap(sortByOrder(nodes)).filter(selector) : wrap(sortByOrder(nodes));
    };
    Cheerio.prototype.contents = function () {
      var nodes = [];
      this._nodes.forEach(function (node) {
        if (node.children) node.children.forEach(function (child) { nodes.push(child); });
      });
      return wrap(nodes);
    };
    Cheerio.prototype.parent = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) {
        if (node.parent && isTag(node.parent)) nodes.push(node.parent);
      });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.parents = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) {
        var current = node.parent;
        while (current && isTag(current)) {
          nodes.push(current);
          current = current.parent;
        }
      });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.closest = function (selector) {
      var groups = parseSelector(selector);
      var nodes = [];
      this._nodes.forEach(function (node) {
        var current = node;
        while (current) {
          if (isTag(current) && matchNodes(current, groups)) { nodes.push(current); break; }
          current = current.parent;
        }
      });
      return wrap(sortByOrder(nodes));
    };
    Cheerio.prototype.siblings = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { siblingsOf(node).forEach(function (sibling) { nodes.push(sibling); }); });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.next = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { var after = nextSiblings(node); if (after.length) nodes.push(after[0]); });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.prev = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { var before = previousSiblings(node); if (before.length) nodes.push(before[before.length - 1]); });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.nextAll = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { nextSiblings(node).forEach(function (sibling) { nodes.push(sibling); }); });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.prevAll = function (selector) {
      var nodes = [];
      this._nodes.forEach(function (node) { previousSiblings(node).forEach(function (sibling) { nodes.push(sibling); }); });
      var wrapper = wrap(sortByOrder(nodes));
      return selector ? wrapper.filter(selector) : wrapper;
    };
    Cheerio.prototype.add = function (selector, context) {
      var extra = this._$ ? this._$(selector, context)._nodes : parseContentNodes(selector);
      return wrap(sortByOrder(this._nodes.concat(extra)));
    };
    Cheerio.prototype.text = function () {
      return this._nodes.map(function (node) { return nodeText(node); }).join('');
    };
    Cheerio.prototype.html = function () {
      if (!this._nodes.length) return null;
      var node = this._nodes[0];
      if (!node || node.type === 'text') return null;
      if (node.type === 'root') return (node.children || []).map(serialize).join('');
      return (node.children || []).map(serialize).join('');
    };
    Cheerio.prototype.toString = function () {
      return this._nodes.map(serialize).join('');
    };
    Cheerio.prototype.attr = function (name, value) {
      if (name === undefined) return undefined;
      if (typeof name === 'object' && name !== null) {
        Object.keys(name).forEach(function (key) { this.attr(key, name[key]); }, this);
        return this;
      }
      if (value === undefined) {
        var first = this._nodes[0];
        if (!first || !first.attribs) return undefined;
        return hasOwn(first.attribs, String(name).toLowerCase()) ? first.attribs[String(name).toLowerCase()] : undefined;
      }
      var keyName = String(name).toLowerCase();
      this._nodes.forEach(function (node) {
        if (isTag(node)) {
          node.attribs = node.attribs || {};
          if (value === null) delete node.attribs[keyName];
          else node.attribs[keyName] = String(value);
        }
      });
      return this;
    };
    Cheerio.prototype.removeAttr = function (name) {
      var keyName = String(name).toLowerCase();
      this._nodes.forEach(function (node) {
        if (isTag(node) && node.attribs) delete node.attribs[keyName];
      });
      return this;
    };
    Cheerio.prototype.prop = function (name, value) {
      if (value === undefined) {
        if (name === 'checked') return !!(this._nodes[0] && this._nodes[0].attribs && hasOwn(this._nodes[0].attribs, 'checked'));
        return this.attr(name);
      }
      return this.attr(name, value);
    };
    Cheerio.prototype.data = function (name, value) {
      if (value !== undefined) return this.attr('data-' + String(name).replace(/[A-Z]/g, function (c) { return '-' + c.toLowerCase(); }), value);
      var dataName = String(name).replace(/[A-Z]/g, function (c) { return '-' + c.toLowerCase(); });
      var raw = this.attr('data-' + dataName);
      if (raw === undefined) return undefined;
      try { return JSON.parse(raw); } catch (e) { return raw; }
    };
    Cheerio.prototype.val = function (value) {
      if (value !== undefined) {
        this._nodes.forEach(function (node) {
          if (!isTag(node)) return;
          if (node.name === 'textarea') node.children = [{ type: 'text', data: String(value), parent: node }];
          else node.attribs.value = String(value);
        });
        return this;
      }
      var first = this._nodes[0];
      if (!first || !isTag(first)) return undefined;
      if (first.name === 'textarea') return nodeText(first);
      if (first.name === 'select') {
        var selected = queryWithin([first], 'option[selected]');
        if (!selected.length) selected = queryWithin([first], 'option');
        return selected.length ? (selected[0].attribs.value !== undefined ? selected[0].attribs.value : nodeText(selected[0])) : '';
      }
      return first.attribs ? first.attribs.value : undefined;
    };
    Cheerio.prototype.hasClass = function (className) {
      var wanted = String(className);
      return this._nodes.some(function (node) { return classList(node).indexOf(wanted) !== -1; });
    };
    Cheerio.prototype.addClass = function (className) {
      var additions = String(className).split(/\s+/).filter(Boolean);
      this._nodes.forEach(function (node) {
        if (!isTag(node)) return;
        var classes = classList(node);
        additions.forEach(function (item) { if (classes.indexOf(item) === -1) classes.push(item); });
        node.attribs['class'] = classes.join(' ');
      });
      return this;
    };
    Cheerio.prototype.removeClass = function (className) {
      this._nodes.forEach(function (node) {
        if (!isTag(node)) return;
        if (className === undefined) {
          delete node.attribs['class'];
          return;
        }
        var removals = String(className).split(/\s+/).filter(Boolean);
        var classes = classList(node).filter(function (item) { return removals.indexOf(item) === -1; });
        if (classes.length) node.attribs['class'] = classes.join(' ');
        else delete node.attribs['class'];
      });
      return this;
    };
    Cheerio.prototype.toggleClass = function (className, state) {
      var names = String(className).split(/\s+/).filter(Boolean);
      names.forEach(function (name) {
        var shouldHave = state === undefined ? !this.hasClass(name) : !!state;
        if (shouldHave) this.addClass(name);
        else this.removeClass(name);
      }, this);
      return this;
    };
    Cheerio.prototype.css = function (name, value) {
      var first = this._nodes[0];
      if (!first || !isTag(first)) return undefined;
      var styles = {};
      var raw = first.attribs && first.attribs.style;
      if (raw) {
        String(raw).split(';').forEach(function (entry) {
          var index = entry.indexOf(':');
          if (index === -1) return;
          styles[entry.slice(0, index).trim().toLowerCase()] = entry.slice(index + 1).trim();
        });
      }
      if (value === undefined) {
        if (typeof name === 'object' && name !== null) return styles;
        return styles[String(name).toLowerCase()];
      }
      var key = String(name).toLowerCase();
      if (value === '' || value === null) delete styles[key];
      else styles[key] = String(value);
      var serialized = Object.keys(styles).map(function (k) { return k + ': ' + styles[k]; }).join('; ');
      this._nodes.forEach(function (node) { if (isTag(node)) node.attribs.style = serialized; });
      return this;
    };

    function resolveContentTargets(content) {
      return parseContentNodes(content).map(function (node) {
        if (node.parent) node.parent.children = node.parent.children.filter(function (child) { return child !== node; });
        node.parent = null;
        return node;
      });
    }

    function detachNode(node) {
      if (node && node.parent) {
        node.parent.children = node.parent.children.filter(function (child) { return child !== node; });
        node.parent = null;
      }
      return node;
    }

    Cheerio.prototype.append = function (content) {
      var additions = resolveContentTargets(content);
      this._nodes.forEach(function (node) {
        if (!isTag(node)) return;
        additions.forEach(function (child) {
          var copy = child;
          copy.parent = node;
          node.children.push(copy);
        });
      });
      return this;
    };
    Cheerio.prototype.prepend = function (content) {
      var additions = resolveContentTargets(content);
      this._nodes.forEach(function (node) {
        if (!isTag(node)) return;
        additions.forEach(function (child) {
          child.parent = node;
          node.children.unshift(child);
        });
      });
      return this;
    };
    Cheerio.prototype.after = function (content) {
      var additions = resolveContentTargets(content);
      this._nodes.forEach(function (node) {
        if (!node.parent) return;
        var index = node.parent.children.indexOf(node);
        if (index === -1) return;
        additions.forEach(function (child, offset) {
          child.parent = node.parent;
          node.parent.children.splice(index + 1 + offset, 0, child);
        });
      });
      return this;
    };
    Cheerio.prototype.before = function (content) {
      var additions = resolveContentTargets(content);
      this._nodes.forEach(function (node) {
        if (!node.parent) return;
        var index = node.parent.children.indexOf(node);
        if (index === -1) return;
        additions.forEach(function (child, offset) {
          child.parent = node.parent;
          node.parent.children.splice(index + offset, 0, child);
        });
      });
      return this;
    };
    Cheerio.prototype.remove = function () {
      this._nodes.forEach(detachNode);
      return this;
    };
    Cheerio.prototype.empty = function () {
      this._nodes.forEach(function (node) { if (isTag(node)) node.children = []; });
      return this;
    };
    Cheerio.prototype.replaceWith = function (content) {
      var replacements = resolveContentTargets(content);
      this._nodes.forEach(function (node) {
        if (!node.parent) return;
        var index = node.parent.children.indexOf(node);
        if (index === -1) return;
        replacements.forEach(function (child, offset) {
          child.parent = node.parent;
          node.parent.children.splice(index + offset, 1, child);
        });
        node.parent = null;
      });
      return this;
    };
    Cheerio.prototype.clone = function () {
      return wrap(this._nodes.map(function (node) {
        var copy = JSON.parse(JSON.stringify({ type: node.type, name: node.name, attribs: node.attribs || {}, data: node.data }));
        copy.parent = null;
        copy.children = [];
        if (node.children) {
          copy.children = node.children.map(function (child) { return deepClone(child, copy); });
        }
        return copy;
      }));
    };
    Cheerio.prototype.index = function () {
      var node = this._nodes[0];
      if (!node || !node.parent) return -1;
      var siblings = node.parent.children || [];
      return siblings.indexOf(node);
    };
    Cheerio.prototype.end = function () { return this; };
    Cheerio.prototype.children = Cheerio.prototype.children;

    if (typeof Symbol !== 'undefined' && Symbol.iterator) {
      Cheerio.prototype[Symbol.iterator] = function () {
        var nodes = this._nodes;
        var index = 0;
        return {
          next: function () {
            if (index >= nodes.length) return { done: true, value: undefined };
            return { done: false, value: nodes[index++] };
          }
        };
      };
    }

    function deepClone(node, parent) {
      if (isText(node)) return { type: 'text', data: node.data, parent: parent };
      var copy = { type: node.type, name: node.name, attribs: Object.assign({}, node.attribs || {}), parent: parent, children: [] };
      copy.children = (node.children || []).map(function (child) { return deepClone(child, copy); });
      return copy;
    }

    function load(html) {
      var root = parseHTML(html);

      function $(selector, context) {
        if (selector === undefined || selector === null || selector === false) return wrap([]);
        if (typeof selector === 'function') {
          try { selector.call(root, $); } catch (e) { /* DOMContentLoaded callback failures are not fatal */ }
          return wrap([root]);
        }
        if (selector instanceof Cheerio) {
          if (context === undefined) return selector;
          selector = selector._nodes;
        }
        if (typeof selector === 'string') {
          if (/^\s*</.test(selector)) return wrap(fragmentNodes(selector));
          var scopes;
          if (context !== undefined && context !== null) {
            if (context instanceof Cheerio) scopes = context._nodes;
            else if (Array.isArray(context)) scopes = context;
            else if (context && context.type) scopes = [context];
            else if (typeof context === 'string') scopes = queryWithin([root], context);
            else scopes = [root];
            if (!scopes.length) return wrap([]);
          } else {
            scopes = [root];
          }
          if (scopes.length === 1 && scopes[0] === root) return wrap(queryWithin([root], selector));
          var found = [];
          scopes.forEach(function (scope) {
            if (typeof scope === 'string') scope = { type: 'tag', name: scope };
            queryWithin([scope], selector).forEach(function (node) { found.push(node); });
          });
          return wrap(sortByOrder(found));
        }
        if (Array.isArray(selector)) {
          var flat = [];
          selector.forEach(function (item) {
            if (item instanceof Cheerio) item._nodes.forEach(function (node) { flat.push(node); });
            else if (item) flat.push(item);
          });
          return wrap(flat);
        }
        if (selector && selector.type) return wrap([selector]);
        return wrap([]);
      }

      $.root = function () { return wrap([root]); };
      $.html = function (selector) {
        if (selector === undefined) return serialize(root);
        if (typeof selector === 'string') {
          var nodes = queryWithin([root], selector);
          return nodes.length ? serialize(nodes[0]) : null;
        }
        if (selector instanceof Cheerio) return selector._nodes.map(serialize).join('');
        return serialize(selector);
      };
      $.text = function () { return nodeText(root); };
      $.contains = function (container, contained) {
        var node = contained;
        while (node) {
          if (node === container) return true;
          node = node.parent;
        }
        return false;
      };
      $.parseHTML = function (source) { return parseHTML(source).children.slice(); };
      $.prototype = Cheerio.prototype;
      return $;
    }

    return { load: load };
  })();

  // ---------------------------------------------------------------------
  // Globals expected by MusicFree plugins
  // ---------------------------------------------------------------------

  var bootTime = Date.now();

  if (typeof globalThis.atob !== 'function') {
    globalThis.atob = function (value) {
      var bytes = base64ToBytes(String(value));
      var out = '';
      for (var i = 0; i < bytes.length; i += 1) out += String.fromCharCode(bytes[i]);
      return out;
    };
  }
  if (typeof globalThis.btoa !== 'function') {
    globalThis.btoa = function (value) {
      var text = String(value);
      var bytes = new Uint8Array(text.length);
      for (var i = 0; i < text.length; i += 1) bytes[i] = text.charCodeAt(i) & 0xff;
      return bytesToBase64(bytes);
    };
  }

  if (typeof globalThis.TextEncoder === 'undefined') {
    globalThis.TextEncoder = function TextEncoder() {};
    globalThis.TextEncoder.prototype.encode = function (value) { return utf8Encode(value); };
  }
  if (typeof globalThis.TextDecoder === 'undefined') {
    globalThis.TextDecoder = function TextDecoder(label, options) {
      var normalized = String(label || 'utf-8').toLowerCase().replace(/_/g, '-');
      if (normalized !== 'utf-8' && normalized !== 'utf8') {
        throw new RangeError('MusicFree 运行时的 TextDecoder 只支持 UTF-8（收到 ' + label + '）');
      }
      this.ignoreBOM = !!(options && options.ignoreBOM);
    };
    globalThis.TextDecoder.prototype.decode = function (input) {
      var text = utf8Decode(toUint8Array(input));
      if (!this.ignoreBOM && text.charCodeAt(0) === 0xfeff) text = text.slice(1);
      return text;
    };
  }

  globalThis.console = {
    log: function () { try { native.log('log', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} },
    info: function () { try { native.log('info', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} },
    debug: function () { try { native.log('debug', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} },
    warn: function () { try { native.log('warn', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} },
    error: function () { try { native.log('error', Array.prototype.map.call(arguments, String).join(' ')); } catch (e) {} }
  };

  var timerSequence = 0;
  var timers = {};

  globalThis.setTimeout = function (callback, delay) {
    var id = (timerSequence += 1);
    var args = Array.prototype.slice.call(arguments, 2);
    var wait = Math.max(0, Number(delay) || 0);
    timers[id] = { callback: callback, args: args, repeat: false, delay: wait };
    native.scheduleTimer(id, wait);
    return id;
  };
  globalThis.setInterval = function (callback, delay) {
    var id = (timerSequence += 1);
    var args = Array.prototype.slice.call(arguments, 2);
    var wait = Math.max(4, Number(delay) || 0);
    timers[id] = { callback: callback, args: args, repeat: true, delay: wait };
    native.scheduleTimer(id, wait);
    return id;
  };
  globalThis.clearTimeout = function (id) {
    if (!hasOwn(timers, id)) return;
    delete timers[id];
    native.cancelTimer(Number(id));
  };
  globalThis.clearInterval = globalThis.clearTimeout;
  globalThis.setImmediate = function (callback) {
    var args = Array.prototype.slice.call(arguments, 1);
    return globalThis.setTimeout.apply(null, [callback, 0].concat(args));
  };
  globalThis.clearImmediate = globalThis.clearTimeout;
  globalThis.queueMicrotask = function (callback) {
    Promise.resolve().then(function () { callback(); });
  };
  globalThis.requestAnimationFrame = function (callback) {
    return globalThis.setTimeout(function () { callback(Date.now()); }, 16);
  };
  globalThis.cancelAnimationFrame = globalThis.clearTimeout;
  globalThis.requestIdleCallback = function (callback) {
    return globalThis.setTimeout(function () {
      callback({ didTimeout: false, timeRemaining: function () { return 50; } });
    }, 1);
  };
  globalThis.cancelIdleCallback = globalThis.clearTimeout;

  globalThis.__mfTimerFired = function (id) {
    var timer = timers[id];
    if (!timer) return;
    if (!timer.repeat) delete timers[id];
    try {
      if (typeof timer.callback === 'string') {
        (new Function(timer.callback))();
      } else if (typeof timer.callback === 'function') {
        timer.callback.apply(null, timer.args);
      }
    } catch (error) {
      try { native.log('error', 'timer callback: ' + describeError(error)); } catch (e) {}
    }
    if (timer.repeat && hasOwn(timers, id)) {
      native.scheduleTimer(id, timer.delay);
    }
  };

  function AbortSignal() {
    this.aborted = false;
    this.reason = undefined;
    this._listeners = [];
  }
  AbortSignal.prototype.addEventListener = function (type, listener) {
    if (type !== 'abort' || typeof listener !== 'function') return;
    if (this.aborted) {
      try { listener.call(this, { type: 'abort', target: this }); } catch (e) {}
      return;
    }
    this._listeners.push(listener);
  };
  AbortSignal.prototype.removeEventListener = function (type, listener) {
    if (type !== 'abort') return;
    this._listeners = this._listeners.filter(function (item) { return item !== listener; });
  };
  AbortSignal.prototype.throwIfAborted = function () {
    if (this.aborted) throw this.reason || new Error('The operation was aborted.');
  };

  function AbortController() {
    this.signal = new AbortSignal();
  }
  AbortController.prototype.abort = function (reason) {
    if (this.signal.aborted) return;
    this.signal.aborted = true;
    this.signal.reason = reason === undefined ? new Error('The operation was aborted.') : reason;
    var listeners = this.signal._listeners.slice();
    this.signal._listeners = [];
    var event = { type: 'abort', target: this.signal };
    listeners.forEach(function (listener) {
      try { listener.call(this.signal, event); } catch (e) {}
    }, this);
  };

  globalThis.AbortController = AbortController;
  globalThis.AbortSignal = AbortSignal;

  globalThis.performance = {
    timeOrigin: bootTime,
    now: function () { return Date.now() - bootTime; }
  };

  if (typeof globalThis.structuredClone !== 'function') {
    globalThis.structuredClone = function (value) {
      if (value === undefined) return undefined;
      return JSON.parse(JSON.stringify(value));
    };
  }

  globalThis.navigator = {
    product: 'MusicFree',
    userAgent: 'MusicFree/1.0.0',
    language: appLang,
    languages: [appLang]
  };

  function randomUUID() {
    var bytes = randomBytes(16);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    var hex = bytesToHex(bytes);
    return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-' +
      hex.slice(16, 20) + '-' + hex.slice(20, 32);
  }

  globalThis.crypto = {
    getRandomValues: function (array) {
      if (!array || typeof array.length !== 'number') throw new TypeError('getRandomValues 需要 TypedArray');
      var bytes = randomBytes(array.byteLength !== undefined ? array.byteLength : array.length);
      var target = toUint8Array(array);
      target.set(bytes.subarray(0, target.length));
      return array;
    },
    randomUUID: randomUUID
  };

  function Headers(init) {
    this._headers = {};
    if (!init) return;
    var self = this;
    if (init instanceof Headers) {
      init.forEach(function (value, key) { self.set(key, value); });
    } else if (Array.isArray(init)) {
      init.forEach(function (pair) { self.append(pair[0], pair[1]); });
    } else if (typeof init.forEach === 'function' && typeof init.get === 'function') {
      init.forEach(function (value, key) { self.set(key, value); });
    } else if (typeof init === 'object') {
      Object.keys(init).forEach(function (key) { self.set(key, init[key]); });
    }
  }
  Headers.prototype.append = function (name, value) {
    var key = String(name).toLowerCase();
    var text = String(value);
    this._headers[key] = hasOwn(this._headers, key) ? this._headers[key] + ', ' + text : text;
  };
  Headers.prototype.set = function (name, value) {
    this._headers[String(name).toLowerCase()] = String(value);
  };
  Headers.prototype.get = function (name) {
    var key = String(name).toLowerCase();
    return hasOwn(this._headers, key) ? this._headers[key] : null;
  };
  Headers.prototype.has = function (name) {
    return hasOwn(this._headers, String(name).toLowerCase());
  };
  Headers.prototype['delete'] = function (name) {
    delete this._headers[String(name).toLowerCase()];
  };
  Headers.prototype.forEach = function (callback, thisArg) {
    var self = this;
    Object.keys(this._headers).forEach(function (key) {
      callback.call(thisArg, self._headers[key], key, self);
    });
  };
  Headers.prototype.entries = function () {
    var pairs = [];
    this.forEach(function (value, key) { pairs.push([key, value]); });
    var index = 0;
    return {
      next: function () {
        return index < pairs.length ? { done: false, value: pairs[index++] } : { done: true, value: undefined };
      }
    };
  };
  Headers.prototype.keys = function () {
    var iterator = this.entries();
    return { next: function () { var step = iterator.next(); return step.done ? step : { done: false, value: step.value[0] }; } };
  };
  Headers.prototype.values = function () {
    var iterator = this.entries();
    return { next: function () { var step = iterator.next(); return step.done ? step : { done: false, value: step.value[1] }; } };
  };
  Headers.prototype[Symbol.iterator] = Headers.prototype.entries;
  globalThis.Headers = Headers;

  function Request(input, init) {
    init = init || {};
    var source = input instanceof Request ? input : null;
    this.url = source ? source.url : String(input);
    this.method = String(init.method || (source && source.method) || 'GET').toUpperCase();
    this.headers = new Headers(init.headers || (source && source.headers) || {});
    this.body = init.body !== undefined ? init.body : (source ? source.body : undefined);
    this.signal = init.signal || (source && source.signal) || null;
  }
  globalThis.Request = Request;

  function Response(body, init) {
    init = init || {};
    this.status = init.status === undefined ? 200 : init.status;
    this.statusText = init.statusText || '';
    this.ok = this.status >= 200 && this.status < 300;
    this.headers = new Headers(init.headers || {});
    this.url = init.url || '';
    this.body = body;
  }
  Response.prototype.text = function () {
    if (this.body instanceof Uint8Array) return Promise.resolve(utf8Decode(this.body));
    if (this.body instanceof ArrayBuffer) return Promise.resolve(utf8Decode(new Uint8Array(this.body)));
    return Promise.resolve(String(this.body === undefined ? '' : this.body));
  };
  Response.prototype.json = function () {
    return this.text().then(function (text) { return JSON.parse(text); });
  };
  Response.prototype.arrayBuffer = function () {
    if (this.body instanceof ArrayBuffer) return Promise.resolve(this.body);
    if (this.body instanceof Uint8Array) return Promise.resolve(toArrayBuffer(this.body));
    return Promise.resolve(toArrayBuffer(utf8Encode(String(this.body === undefined ? '' : this.body))));
  };
  globalThis.Response = Response;

  // ---------------------------------------------------------------------
  // HTTP bridge + shared request pipeline
  // ---------------------------------------------------------------------

  var pendingRequests = {};
  var nextRequestSequence = 0;

  function headersToPlain(source) {
    var out = {};
    if (!source) return out;
    if (typeof source.forEach === 'function' && typeof source.get === 'function') {
      source.forEach(function (value, key) { out[String(key).toLowerCase()] = String(value); });
      return out;
    }
    Object.keys(source).forEach(function (key) {
      var value = source[key];
      if (typeof value === 'function' || value === undefined || value === null) return;
      out[key] = Array.isArray(value) ? value.join(', ') : String(value);
    });
    return out;
  }

  function createAxiosError(message, config, response, code) {
    var error = new Error(message);
    error.isAxiosError = true;
    error.config = config;
    if (response) {
      error.response = response;
      error.status = response.status;
    }
    if (code) error.code = code;
    else if (!response) error.code = 'ERR_NETWORK';
    return error;
  }

  function fetchResponseHeaders(rawHeaders) {
    var out = {};
    var source = rawHeaders || {};
    Object.keys(source).forEach(function (key) {
      out[String(key).toLowerCase()] = String(source[key]);
    });
    return out;
  }

  function abortError() {
    var error = new Error('The operation was aborted.');
    error.name = 'AbortError';
    error.code = 'ERR_CANCELED';
    error.isAxiosError = true;
    return error;
  }

  function performRequest(config) {
    return new Promise(function (resolve, reject) {
      var method = String(config.method || 'GET').toUpperCase();
      var base = config.baseURL;
      var rawURL = config.url;
      var url = rawURL === undefined || rawURL === null ? (base || '') : String(rawURL);
      if (base && url && !/^[a-zA-Z][a-zA-Z0-9+.\-]*:\/\//.test(url)) {
        url = trimSlash(base) + '/' + url.replace(/^\/+/, '');
      }
      if (config.params !== undefined && config.params !== null) {
        var serialized;
        if (typeof config.paramsSerializer === 'function') {
          serialized = config.paramsSerializer(config.params);
        } else if (config.paramsSerializer && typeof config.paramsSerializer.serialize === 'function') {
          serialized = config.paramsSerializer.serialize(config.params);
        } else {
          serialized = axiosSerializeParams(config.params);
        }
        if (serialized) {
          var hashIndex = url.indexOf('#');
          var suffix = '';
          if (hashIndex !== -1) {
            suffix = url.slice(hashIndex);
            url = url.slice(0, hashIndex);
          }
          url += (url.indexOf('?') === -1 ? '?' : '&') + serialized + suffix;
        }
      }
      if (!url) {
        reject(createAxiosError('Invalid URL', config, null, 'ERR_INVALID_URL'));
        return;
      }

      var headers = headersToPlain(config.headers);
      var signal = config.signal;
      if (!signal && config.cancelToken && typeof config.cancelToken.addEventListener === 'function') {
        signal = config.cancelToken;
      }
      if (signal && signal.aborted) {
        reject(abortError());
        return;
      }

      var body;
      var bodyBase64;
      var data = config.data;
      if (data !== undefined && data !== null) {
        if (typeof data === 'string') {
          body = data;
        } else if (typeof URLSearchParams !== 'undefined' && data instanceof URLSearchParams) {
          body = data.toString();
          if (!hasHeader(headers, 'Content-Type')) headers['Content-Type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
        } else if (data instanceof ArrayBuffer || (typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView && ArrayBuffer.isView(data))) {
          bodyBase64 = bytesToBase64(toUint8Array(data));
        } else if (typeof data === 'object' && data !== null) {
          body = JSON.stringify(data);
          if (!hasHeader(headers, 'Content-Type')) headers['Content-Type'] = 'application/json';
        } else {
          body = String(data);
        }
      }

      if (config.auth && typeof config.auth === 'object' && !hasHeader(headers, 'Authorization')) {
        var username = config.auth.username !== undefined ? String(config.auth.username) : '';
        var password = config.auth.password !== undefined ? String(config.auth.password) : '';
        headers.Authorization = 'Basic ' + bytesToBase64(utf8Encode(username + ':' + password));
      }

      var timeout = config.timeout;
      if (timeout === undefined || timeout === null) timeout = 20000;
      timeout = Number(timeout);
      if (!isFinite(timeout) || timeout <= 0) timeout = 120000;
      timeout = Math.max(1000, Math.min(120000, timeout));

      var responseType = String(config.responseType || 'json').toLowerCase();
      if (responseType !== 'arraybuffer' && responseType !== 'text') responseType = 'json';

      var id = (nextRequestSequence += 1);
      var entry = {
        resolve: resolve,
        reject: reject,
        config: config,
        aborted: false,
        cleanup: null
      };
      pendingRequests[id] = entry;

      if (signal && typeof signal.addEventListener === 'function') {
        var onAbort = function () {
          if (!pendingRequests[id]) return;
          delete pendingRequests[id];
          try { native.cancelHTTPRequest(id); } catch (e) {}
          reject(abortError());
        };
        signal.addEventListener('abort', onAbort);
        entry.cleanup = function () { signal.removeEventListener('abort', onAbort); };
      }

      var options = {
        method: method,
        headers: headers,
        body: body,
        bodyBase64: bodyBase64,
        timeoutMs: timeout,
        responseType: responseType
      };
      try {
        native.httpRequest(id, url, JSON.stringify(options));
      } catch (error) {
        delete pendingRequests[id];
        if (entry.cleanup) entry.cleanup();
        reject(createAxiosError(describeError(error), config, null, 'ERR_NETWORK'));
      }
    });
  }

  function hasHeader(headers, name) {
    var lower = String(name).toLowerCase();
    return Object.keys(headers || {}).some(function (key) { return key.toLowerCase() === lower; });
  }

  globalThis.__mfHttpResponse = function (id, errorMessage, responseJSON) {
    var entry = pendingRequests[id];
    if (!entry) return;
    delete pendingRequests[id];
    if (entry.cleanup) {
      try { entry.cleanup(); } catch (e) {}
      entry.cleanup = null;
    }
    if (errorMessage) {
      entry.reject(createAxiosError(String(errorMessage), entry.config, null, 'ERR_NETWORK'));
      return;
    }
    var payload;
    try {
      payload = JSON.parse(responseJSON);
    } catch (error) {
      entry.reject(createAxiosError('无法解析服务器响应', entry.config, null, 'ERR_BAD_RESPONSE'));
      return;
    }
    var responseData = payload.data;
    if (payload.dataBase64 !== undefined && payload.dataBase64 !== null) {
      var bytes = base64ToBytes(payload.dataBase64);
      responseData = toArrayBuffer(bytes);
    }
    var response = {
      data: responseData,
      status: payload.status,
      statusText: payload.statusText || '',
      headers: createHeaderContainer(fetchResponseHeaders(payload.headers)),
      config: entry.config,
      request: {
        responseURL: payload.responseURL || '',
        res: { responseUrl: payload.responseURL || '' }
      }
    };
    entry.resolve(response);
  };

  // The raw param serializer mirrors axios' default bracket style (a[]=1&a[]=2).
  function axiosSerializeParams(params) {
    if (params === null || params === undefined) return '';
    if (typeof URLSearchParams !== 'undefined' && params instanceof URLSearchParams) return params.toString();
    var pairs = [];
    function build(value, path) {
      if (value === undefined) return;
      if (value === null) { pairs.push([path, '']); return; }
      if (Array.isArray(value)) {
        value.forEach(function (item, index) {
          var itemPath = path + '[' + (item !== null && typeof item === 'object' && !(item instanceof Date) ? index : '') + ']';
          if (item === null) pairs.push([itemPath, '']);
          else if (item instanceof Date) pairs.push([itemPath, item.toISOString()]);
          else if (typeof item === 'object') build(item, path + '[' + index + ']');
          else pairs.push([itemPath, String(item)]);
        });
        return;
      }
      if (value instanceof Date) { pairs.push([path, value.toISOString()]); return; }
      if (typeof value === 'object') {
        Object.keys(value).forEach(function (key) { build(value[key], path + '[' + key + ']'); });
        return;
      }
      pairs.push([path, String(value)]);
    }
    if (Array.isArray(params)) {
      params.forEach(function (value, index) { build(value, String(index)); });
    } else {
      Object.keys(params).forEach(function (key) { build(params[key], key); });
    }
    function encode(value) {
      return encodeURIComponent(String(value))
        .replace(/%3A/gi, ':')
        .replace(/%24/g, '$')
        .replace(/%2C/gi, ',')
        .replace(/%20/g, '+')
        .replace(/%5B/gi, '[')
        .replace(/%5D/gi, ']');
    }
    return pairs.map(function (pair) {
      return encode(pair[0]) + '=' + encode(pair[1]);
    }).join('&');
  }

  // ---------------------------------------------------------------------
  // axios
  // ---------------------------------------------------------------------

  function createHeaderContainer(headers) {
    headers = headers || {};
    Object.defineProperties(headers, {
      get: {
        value: function (name, parser) {
          var key = findHeaderKey(this, name);
          if (key === undefined) return undefined;
          return typeof parser === 'function' ? parser(this[key]) : this[key];
        },
        enumerable: false, configurable: true, writable: true
      },
      set: {
        value: function (name, value) {
          if (name && typeof name === 'object') {
            var self = this;
            Object.keys(name).forEach(function (key) { self.set(key, name[key]); });
            return this;
          }
          setHeaderValue(this, String(name), value);
          return this;
        },
        enumerable: false, configurable: true, writable: true
      },
      has: {
        value: function (name) { return findHeaderKey(this, name) !== undefined; },
        enumerable: false, configurable: true, writable: true
      },
      'delete': {
        value: function (name) {
          var key = findHeaderKey(this, name);
          if (key !== undefined) delete this[key];
          return this;
        },
        enumerable: false, configurable: true, writable: true
      },
      toJSON: {
        value: function () { return headersToPlain(this); },
        enumerable: false, configurable: true, writable: true
      }
    });
    return headers;
  }

  function findHeaderKey(headers, name) {
    var lower = String(name).toLowerCase();
    var keys = Object.keys(headers || {});
    for (var i = 0; i < keys.length; i += 1) {
      if (keys[i].toLowerCase() === lower) return keys[i];
    }
    return undefined;
  }

  function setHeaderValue(headers, name, value) {
    if (value === undefined || value === null) return;
    var existing = findHeaderKey(headers, name);
    if (existing !== undefined && existing !== name) delete headers[existing];
    headers[name] = Array.isArray(value) ? value.join(', ') : String(value);
  }

  function mergeHeaderSources(target, source) {
    if (!source) return target;
    if (typeof source.forEach === 'function' && typeof source.get === 'function') {
      source.forEach(function (value, key) { setHeaderValue(target, String(key), value); });
      return target;
    }
    if (Array.isArray(source)) {
      source.forEach(function (pair) { setHeaderValue(target, pair[0], pair[1]); });
      return target;
    }
    Object.keys(source).forEach(function (key) {
      var value = source[key];
      if (typeof value === 'function' || value === undefined || value === null) return;
      if (value && typeof value === 'object' && !Array.isArray(value)) return;
      setHeaderValue(target, key, value);
    });
    return target;
  }

  function resolveRequestHeaders(defaults, method, inlineHeaders) {
    var target = {};
    var defaultHeaders = defaults && defaults.headers;
    if (defaultHeaders) {
      mergeHeaderSources(target, defaultHeaders.common);
      mergeHeaderSources(target, defaultHeaders[method]);
      Object.keys(defaultHeaders).forEach(function (key) {
        if (key === 'common' || key === method) return;
        var value = defaultHeaders[key];
        if (value && typeof value === 'object') return;
        setHeaderValue(target, key, value);
      });
    }
    mergeHeaderSources(target, inlineHeaders);
    return createHeaderContainer(target);
  }

  function mergeDefaultConfig(base, extra) {
    var out = {};
    Object.keys(base || {}).forEach(function (key) { out[key] = base[key]; });
    Object.keys(extra || {}).forEach(function (key) {
      if (key === 'headers') return;
      out[key] = extra[key];
    });
    var baseHeaders = (base && base.headers) || {};
    var extraHeaders = (extra && extra.headers) || {};
    var merged = {};
    ['common', 'get', 'post', 'put', 'patch', 'delete', 'head', 'options'].forEach(function (group) {
      if (baseHeaders[group] || extraHeaders[group]) {
        merged[group] = {};
        mergeHeaderSources(merged[group], baseHeaders[group]);
        mergeHeaderSources(merged[group], extraHeaders[group]);
      }
    });
    Object.keys(baseHeaders).forEach(function (key) {
      if (merged[key] !== undefined || (extraHeaders && extraHeaders[key] !== undefined)) return;
      var value = baseHeaders[key];
      if (value && typeof value === 'object' && !Array.isArray(value)) return;
      merged[key] = value;
    });
    Object.keys(extraHeaders).forEach(function (key) {
      if (merged[key] !== undefined && merged[key] !== null && typeof merged[key] === 'object') return;
      var value = extraHeaders[key];
      if (value && typeof value === 'object' && !Array.isArray(value)) return;
      merged[key] = value;
    });
    out.headers = merged;
    return out;
  }

  function makeInterceptorManager() {
    var handlers = [];
    return {
      use: function (fulfilled, rejected) {
        var id = handlers.length + 1;
        handlers.push({ id: id, fulfilled: fulfilled, rejected: rejected, active: true });
        return id;
      },
      eject: function (id) {
        handlers.forEach(function (handler) { if (handler.id === id) handler.active = false; });
      },
      clear: function () { handlers = []; },
      _handlers: function () { return handlers.filter(function (handler) { return handler.active; }); }
    };
  }

  function runInterceptors(manager, value) {
    var chain = typeof value === 'object' && value && typeof value.then === 'function'
      ? value
      : Promise.resolve(value);
    manager._handlers().forEach(function (handler) {
      chain = chain.then(handler.fulfilled, handler.rejected);
    });
    return chain;
  }

  function makeAxios(instanceDefaults) {
    var requestInterceptors = makeInterceptorManager();
    var responseInterceptors = makeInterceptorManager();

    function resolveConfig(inlineConfig) {
      var inline = inlineConfig || {};
      var method = String(inline.method || instanceDefaults.method || 'get').toLowerCase();
      var config = {};
      Object.keys(instanceDefaults).forEach(function (key) {
        if (key === 'headers') return;
        config[key] = instanceDefaults[key];
      });
      Object.keys(inline).forEach(function (key) {
        if (key === 'headers') return;
        config[key] = inline[key];
      });
      config.method = method;
      config.headers = resolveRequestHeaders(instanceDefaults, method, inline.headers);
      return config;
    }

    function sendRequest(config) {
      return performRequest(config).then(function (response) {
        var validate = config && config.validateStatus;
        if (typeof validate !== 'function') {
          validate = function (status) { return status >= 200 && status < 300; };
        }
        var accepted = true;
        try { accepted = validate(response.status); } catch (e) { accepted = false; }
        if (accepted) return response;
        throw createAxiosError('Request failed with status code ' + response.status, config, response);
      }).catch(function (error) {
        if (error && error.isAxiosError) throw error;
        throw createAxiosError(error && error.message ? error.message : String(error), config, null, 'ERR_NETWORK');
      });
    }

    function dispatch(config) {
      return runInterceptors(requestInterceptors, config).then(function (finalConfig) {
        return sendRequest(finalConfig);
      }).then(function (response) {
        return runInterceptors(responseInterceptors, response);
      }, function (error) {
        var rejected = Promise.reject(error);
        if (typeof rejected.catch === 'function') rejected.catch(function () {});
        return runInterceptors(responseInterceptors, rejected);
      });
    }

    var instance = function axiosInstance(configOrURL, maybeConfig) {
      if (typeof configOrURL === 'string') {
        var inline = {};
        Object.keys(maybeConfig || {}).forEach(function (key) { inline[key] = maybeConfig[key]; });
        inline.url = configOrURL;
        return dispatch(resolveConfig(inline));
      }
      return dispatch(resolveConfig(configOrURL || {}));
    };

    instance.defaults = instanceDefaults;
    instance.interceptors = { request: requestInterceptors, response: responseInterceptors };

    instance.request = function (configOrURL, maybeConfig) {
      return instance(configOrURL, maybeConfig);
    };
    instance.get = function (url, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'get';
      inline.url = url;
      return instance(inline);
    };
    instance.delete = function (url, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'delete';
      inline.url = url;
      return instance(inline);
    };
    instance.head = function (url, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'head';
      inline.url = url;
      return instance(inline);
    };
    instance.options = function (url, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'options';
      inline.url = url;
      return instance(inline);
    };
    instance.post = function (url, data, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'post';
      inline.url = url;
      inline.data = data;
      return instance(inline);
    };
    instance.put = function (url, data, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'put';
      inline.url = url;
      inline.data = data;
      return instance(inline);
    };
    instance.patch = function (url, data, config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      inline.method = 'patch';
      inline.url = url;
      inline.data = data;
      return instance(inline);
    };
    instance.getUri = function (config) {
      var inline = {};
      Object.keys(config || {}).forEach(function (key) { inline[key] = config[key]; });
      var full = resolveConfig(inline);
      var url = full.url || full.baseURL || '';
      if (full.baseURL && url && !/^[a-zA-Z][a-zA-Z0-9+.\-]*:\/\//.test(url)) {
        url = trimSlash(full.baseURL) + '/' + String(url).replace(/^\/+/, '');
      }
      if (full.params) {
        var serialized = typeof full.paramsSerializer === 'function'
          ? full.paramsSerializer(full.params)
          : (full.paramsSerializer && full.paramsSerializer.serialize ? full.paramsSerializer.serialize(full.params) : axiosSerializeParams(full.params));
        if (serialized) url += (url.indexOf('?') === -1 ? '?' : '&') + serialized;
      }
      return url;
    };
    instance.create = function (extraDefaults) {
      return makeAxios(mergeDefaultConfig(instanceDefaults, extraDefaults || {}));
    };
    return instance;
  }

  var axiosDefaults = {
    headers: {
      common: {
        Accept: 'application/json, text/plain, */*',
        'User-Agent': 'MusicFree/1.0.0'
      },
      get: {},
      post: {},
      put: {},
      patch: {},
      delete: {},
      head: {},
      options: {}
    },
    timeout: 20000,
    maxRedirects: 21
  };

  var axios = makeAxios(axiosDefaults);
  axios.default = axios;
  axios.isAxiosError = function (error) { return !!(error && error.isAxiosError); };
  axios.isCancel = function (error) { return !!(error && error.code === 'ERR_CANCELED'); };
  axios.all = function (promises) { return Promise.all(promises); };
  axios.spread = function (callback) {
    return function (array) { return callback.apply(null, array); };
  };
  axios.CancelToken = {
    source: function () {
      var controller = new AbortController();
      return { token: controller.signal, cancel: function (reason) { controller.abort(reason); } };
    }
  };

  // ---------------------------------------------------------------------
  // fetch
  // ---------------------------------------------------------------------

  globalThis.fetch = function (input, init) {
    init = init || {};
    var isRequest = typeof Request === 'function' && input instanceof Request;
    var url = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
    var method = String(init.method || (isRequest && input.method) || 'GET').toUpperCase();
    var headersSource = init.headers !== undefined ? init.headers : (isRequest ? input.headers : null);
    var headers = {};
    var accept = true;
    if (headersSource) {
      if (typeof headersSource.forEach === 'function' && typeof headersSource.get === 'function') {
        headersSource.forEach(function (value, key) { headers[String(key).toLowerCase()] = String(value); });
      } else {
        Object.keys(headersSource).forEach(function (key) {
          var value = headersSource[key];
          if (value === undefined || value === null || typeof value === 'function') return;
          headers[key] = Array.isArray(value) ? value.join(', ') : String(value);
        });
      }
    }
    if (!('accept' in headers) && !hasHeader(headers, 'Accept')) headers.Accept = '*/*';
    var body = init.body !== undefined ? init.body : (isRequest ? input.body : undefined);
    var signal = init.signal || (isRequest ? input.signal : null);
    var requestConfig = {
      url: url,
      method: method,
      headers: headers,
      data: body,
      responseType: 'arraybuffer',
      signal: signal,
      timeout: init.timeout,
      validateStatus: function () { return true; }
    };
    return performRequest(requestConfig).then(function (raw) {
      var bytes = raw.data instanceof ArrayBuffer ? new Uint8Array(raw.data) : new Uint8Array(0);
      var responseHeaders = new Headers(raw.headers);
      var response = {
        ok: raw.status >= 200 && raw.status < 300,
        status: raw.status,
        statusText: raw.statusText || '',
        headers: responseHeaders,
        url: raw.request.responseURL || url,
        redirected: false,
        type: 'basic',
        bodyUsed: false,
        text: function () {
          var text = utf8Decode(bytes);
          if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
          return Promise.resolve(text);
        },
        json: function () {
          return response.text().then(function (text) { return JSON.parse(text); });
        },
        arrayBuffer: function () {
          return Promise.resolve(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
        },
        clone: function () { return response; }
      };
      return response;
    });
  };

  // ---------------------------------------------------------------------
  // Node-style url helpers (legacy API surface)
  // ---------------------------------------------------------------------

  var urlModule = {
    URL: URL,
    URLSearchParams: URLSearchParams,
    parse: function (value, parseQueryString) {
      try {
        var parsed = new URL(String(value));
        var query = parsed.search ? parsed.search.slice(1) : '';
        var result = {
          href: parsed.href,
          protocol: parsed.protocol,
          host: parsed.host,
          hostname: parsed.hostname,
          port: parsed.port,
          pathname: parsed.pathname,
          search: parsed.search || null,
          query: parseQueryString ? qs.parse(query) : (query || null),
          hash: parsed.hash || null,
          path: parsed.pathname + (parsed.search || ''),
          auth: parsed.username ? parsed.username + (parsed.password ? ':' + parsed.password : '') : null
        };
        return result;
      } catch (error) {
        return { href: String(value), pathname: String(value), path: String(value) };
      }
    },
    format: function (value) {
      if (typeof value === 'string') return value;
      return buildURLHref({
        protocol: value.protocol || '',
        hasAuthority: value.host !== undefined || value.hostname !== undefined,
        username: value.auth ? String(value.auth).split(':')[0] : '',
        password: value.auth && String(value.auth).indexOf(':') !== -1 ? String(value.auth).split(':')[1] : '',
        hostname: value.hostname || (value.host ? String(value.host).split(':')[0] : ''),
        port: value.port || '',
        pathname: value.pathname || '',
        search: value.search || (value.query ? ('?' + (typeof value.query === 'string' ? value.query : qs.stringify(value.query))) : ''),
        hash: value.hash || ''
      });
    },
    resolve: function (from, to) {
      try { return new URL(String(to), String(from)).href; } catch (e) { return String(to); }
    }
  };

  // ---------------------------------------------------------------------
  // Module registry / require
  // ---------------------------------------------------------------------

  var builtinModules = {
    axios: axios,
    'crypto-js': CryptoJS,
    crypto: nodeCrypto,
    buffer: { Buffer: BufferCtor, default: { Buffer: BufferCtor } },
    url: urlModule,
    dayjs: dayjs,
    qs: qs,
    he: he,
    cheerio: cheerioModule,
    'musicfree/storage': storageModule,
    '@musicfree/storage': storageModule,
    '@react-native-cookies/cookies': cookieStub
  };
  if (bigIntegerModule) builtinModules['big-integer'] = bigIntegerModule;

  function requireModule(name) {
    var key = String(name);
    if (key.indexOf('node:') === 0) key = key.slice(5);
    if (hasOwn(builtinModules, key)) return builtinModules[key];
    if (key.indexOf('crypto-js/') === 0) {
      var sub = key.slice('crypto-js/'.length).toLowerCase();
      if (sub === 'md5') return CryptoJS.MD5;
      if (sub === 'sha1') return CryptoJS.SHA1;
      if (sub === 'sha256') return CryptoJS.SHA256;
      if (sub === 'sha512') return CryptoJS.SHA512;
      if (sub === 'aes') return CryptoJS.AES;
      if (sub === 'enc-base64') return CryptoJS.enc.Base64;
      if (sub === 'enc-hex') return CryptoJS.enc.Hex;
      if (sub === 'enc-utf8') return CryptoJS.enc.Utf8;
      if (sub === 'core') return CryptoJS;
    }
    if (key.indexOf('dayjs/plugin/') === 0) return {};
    if (key === 'axios/dist/axios' || key === 'axios/dist/axios.min.js') return axios;
    throw new Error(
      'MusicFree 运行时不支持模块 "' + name + '"。内置模块：axios、qs、he、crypto-js、buffer、url、dayjs、cheerio' +
      (bigIntegerModule ? '、big-integer' : '') + '、musicfree/storage。'
    );
  }
  requireModule.cache = builtinModules;

  globalThis.require = requireModule;
  globalThis.__musicfree_require = requireModule;

  // ---------------------------------------------------------------------
  // Plugin environment
  // ---------------------------------------------------------------------

  function normalizeUserVariables(raw) {
    var value = raw;
    if (typeof value === 'string') {
      try { value = JSON.parse(value); } catch (error) { value = null; }
    }
    if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
    var out = {};
    Object.keys(value).forEach(function (key) {
      var item = value[key];
      if (item === undefined || item === null) return;
      if (typeof item === 'string') {
        out[String(key)] = item;
      } else if (typeof item === 'number' || typeof item === 'boolean') {
        out[String(key)] = String(item);
      } else {
        try { out[String(key)] = JSON.stringify(item); } catch (error) {}
      }
    });
    return out;
  }

  var userVariables = normalizeUserVariables(
    typeof globalThis.__mfUserVariables !== 'undefined' && globalThis.__mfUserVariables !== null
      ? globalThis.__mfUserVariables
      : globalThis.__mfUserVariablesJSON
  );
  globalThis.env = {
    getUserVariables: function () { return userVariables; },
    userVariables: userVariables,
    os: 'ios',
    appVersion: appVersion,
    lang: appLang,
    capabilities: { structuredLyric: false }
  };

  globalThis.process = {
    env: globalThis.env,
    platform: 'ios',
    version: appVersion,
    arch: 'arm64',
    nextTick: function (callback) {
      var args = Array.prototype.slice.call(arguments, 1);
      Promise.resolve().then(function () { callback.apply(null, args); });
    },
    ensurePluginInitialized: Promise.resolve()
  };

  // ---------------------------------------------------------------------
  // CommonJS plugin loading and invocation
  // ---------------------------------------------------------------------

  var pluginModule = { exports: {} };
  var pluginExports = null;

  function stringArray(value) {
    if (!Array.isArray(value)) return [];
    var out = [];
    value.forEach(function (item) {
      if (typeof item === 'string') out.push(item);
    });
    return out;
  }

  function pluginUserVariables(exported) {
    var source = [];
    if (exported && Array.isArray(exported.userVariables)) source = exported.userVariables;
    var out = [];
    var seen = {};
    source.forEach(function (item) {
      var descriptor = null;
      if (typeof item === 'string') {
        var directKey = item.trim();
        if (directKey) descriptor = { key: directKey, name: directKey };
      } else if (item && typeof item === 'object') {
        if (item.key === undefined || item.key === null) return;
        var key = String(item.key).trim();
        if (!key) return;
        var name = typeof item.name === 'string' ? item.name.trim() : '';
        descriptor = { key: key, name: name || key };
        if (typeof item.hint === 'string' && item.hint.trim()) descriptor.hint = item.hint;
        if (typeof item.type === 'string' && item.type.trim()) descriptor.type = item.type;
        if (item.secure === true) descriptor.secure = true;
        if (typeof item.defaultValue === 'string') {
          descriptor.defaultValue = item.defaultValue;
        } else if (typeof item.defaultValue === 'number' || typeof item.defaultValue === 'boolean') {
          descriptor.defaultValue = String(item.defaultValue);
        }
      }
      if (!descriptor || Object.prototype.hasOwnProperty.call(seen, descriptor.key)) return;
      seen[descriptor.key] = true;
      out.push(descriptor);
    });
    return out;
  }

  function pluginQualityKeys(exported) {
    var candidates = [exported.supportedQualities, exported.qualitys, exported.qualities];
    for (var i = 0; i < candidates.length; i += 1) {
      if (Array.isArray(candidates[i])) return stringArray(candidates[i]);
    }
    return [];
  }

  globalThis.__mfLoadPlugin = function (source) {
    try {
      if (typeof source !== 'string') throw new Error('插件源码不是文本');
      var code = source;
      if (code.charCodeAt(0) === 0xfeff) code = code.slice(1);
      if (code.slice(0, 2) === '#!') {
        var newline = code.indexOf('\n');
        code = newline === -1 ? '' : code.slice(newline + 1);
      }

      pluginModule = { exports: {} };
      globalThis.module = pluginModule;
      globalThis.exports = pluginModule.exports;
      pluginExports = null;

      var factory = new Function(
        'require',
        'module',
        'exports',
        '__filename',
        '__dirname',
        "'use strict';\n" + code
      );
      factory.call(pluginModule.exports, requireModule, pluginModule, pluginModule.exports, 'plugin.js', '/');

      var exported = pluginModule.exports;
      if (exported && typeof exported === 'object' && exported.default &&
          typeof exported.default === 'object' && exported.default.platform && !exported.platform) {
        exported = exported.default;
      }
      if (!exported || (typeof exported !== 'object' && typeof exported !== 'function')) {
        throw new Error('插件没有导出 module.exports 对象');
      }
      if (typeof exported.platform !== 'string' || !exported.platform.trim()) {
        throw new Error('插件缺少 platform 字段（不是有效的 MusicFree 插件）');
      }
      pluginExports = exported;

      var methods = [];
      Object.keys(exported).forEach(function (key) {
        if (typeof exported[key] === 'function') methods.push(key);
      });
      var userVariableDescriptors = pluginUserVariables(exported);
      var descriptor = {
        platform: exported.platform,
        name: typeof exported.name === 'string' ? exported.name : '',
        version: typeof exported.version === 'string' ? exported.version : '0.0.0',
        author: typeof exported.author === 'string' ? exported.author : '',
        description: typeof exported.description === 'string' ? exported.description : '',
        homepage: typeof exported.homepage === 'string' ? exported.homepage : '',
        srcUrl: typeof exported.srcUrl === 'string' ? exported.srcUrl : null,
        supportedSearchType: stringArray(exported.supportedSearchType),
        qualitys: pluginQualityKeys(exported),
        methods: methods,
        userVariableKeys: userVariableDescriptors.map(function (item) { return item.key; }),
        userVariables: userVariableDescriptors
      };
      return JSON.stringify(descriptor);
    } catch (error) {
      pluginExports = null;
      return JSON.stringify({ error: describeError(error) });
    }
  };

  globalThis.__mfInvoke = function (invokeId, method, argumentsJSON) {
    try {
      if (!pluginExports) {
        native.rejectInvocation(invokeId, '插件尚未加载');
        return;
      }
      var handler = pluginExports[method];
      if (typeof handler !== 'function') {
        native.rejectInvocation(invokeId, '插件未实现 ' + method + ' 方法');
        return;
      }
      var args;
      try { args = JSON.parse(argumentsJSON); } catch (error) {
        native.rejectInvocation(invokeId, '调用参数无效');
        return;
      }
      if (!Array.isArray(args)) args = [args];
      var result;
      try {
        result = handler.apply(pluginExports, args);
      } catch (error) {
        native.rejectInvocation(invokeId, describeError(error));
        return;
      }
      Promise.resolve(result).then(function (value) {
        var json;
        try {
          json = JSON.stringify(value === undefined ? null : value);
        } catch (error) {
          native.rejectInvocation(invokeId, '插件返回值无法序列化：' + describeError(error));
          return;
        }
        native.resolveInvocation(invokeId, json === undefined ? 'null' : json);
      }, function (error) {
        native.rejectInvocation(invokeId, describeError(error));
      });
    } catch (error) {
      try { native.rejectInvocation(invokeId, describeError(error)); } catch (e) {}
    }
  };
})();
"""#
}
