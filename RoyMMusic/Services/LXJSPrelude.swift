import Foundation

/// JavaScript prelude injected before an LX custom-source script.
///
/// It creates `globalThis.lx` and the small browser-like surface that LX
/// scripts expect. Network and cryptographic operations are delegated to the
/// native bridge, which is removed from the global object after the closure
/// captures it.
enum LXJSPrelude {
    static let source: String = #"""
    (() => {
      'use strict'

      const bridge = globalThis.__lxNative
      delete globalThis.__lxNative

      const metadata = {
        name: globalThis.__lxMetaName || '',
        description: globalThis.__lxMetaDescription || '',
        version: globalThis.__lxMetaVersion || '',
        author: globalThis.__lxMetaAuthor || '',
        homepage: globalThis.__lxMetaHomepage || '',
        rawScript: globalThis.__lxRawScript || '',
      }
      delete globalThis.__lxMetaName
      delete globalThis.__lxMetaDescription
      delete globalThis.__lxMetaVersion
      delete globalThis.__lxMetaAuthor
      delete globalThis.__lxMetaHomepage
      delete globalThis.__lxRawScript

      globalThis.global = globalThis
      globalThis.window = globalThis
      globalThis.self = globalThis

      const b64Chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

      function bytesToBase64(bytes) {
        let result = ''
        for (let index = 0; index < bytes.length; index += 3) {
          const first = bytes[index]
          const second = index + 1 < bytes.length ? bytes[index + 1] : 0
          const third = index + 2 < bytes.length ? bytes[index + 2] : 0
          result += b64Chars[first >> 2]
          result += b64Chars[((first & 3) << 4) | (second >> 4)]
          result += index + 1 < bytes.length
            ? b64Chars[((second & 15) << 2) | (third >> 6)]
            : '='
          result += index + 2 < bytes.length ? b64Chars[third & 63] : '='
        }
        return result
      }

      function base64ToBytes(value) {
        let text = String(value || '').replace(/\s+/g, '')
        text = text.replace(/-/g, '+').replace(/_/g, '/')
        while (text.length % 4 !== 0) text += '='
        const bytes = []
        for (let index = 0; index < text.length; index += 4) {
          const first = b64Chars.indexOf(text[index])
          const second = b64Chars.indexOf(text[index + 1])
          const third = text[index + 2] === '=' ? -1 : b64Chars.indexOf(text[index + 2])
          const fourth = text[index + 3] === '=' ? -1 : b64Chars.indexOf(text[index + 3])
          if (first < 0 || second < 0) throw new Error('Invalid base64 input')
          bytes.push((first << 2) | (second >> 4))
          if (third >= 0) {
            bytes.push(((second & 15) << 4) | (third >> 2))
            if (fourth >= 0) bytes.push(((third & 3) << 6) | fourth)
          }
        }
        return bytes
      }

      function utf8Encode(value) {
        const bytes = []
        const text = String(value)
        for (let index = 0; index < text.length; index += 1) {
          let code = text.charCodeAt(index)
          if (code >= 0xd800 && code <= 0xdbff && index + 1 < text.length) {
            const next = text.charCodeAt(index + 1)
            if (next >= 0xdc00 && next <= 0xdfff) {
              code = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00)
              index += 1
            }
          }
          if (code < 0x80) {
            bytes.push(code)
          } else if (code < 0x800) {
            bytes.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f))
          } else if (code < 0x10000) {
            bytes.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f))
          } else {
            bytes.push(
              0xf0 | (code >> 18),
              0x80 | ((code >> 12) & 0x3f),
              0x80 | ((code >> 6) & 0x3f),
              0x80 | (code & 0x3f)
            )
          }
        }
        return bytes
      }

      function utf8Decode(bytes) {
        let result = ''
        let index = 0
        while (index < bytes.length) {
          const first = bytes[index]
          if (first < 0x80) {
            result += String.fromCharCode(first)
            index += 1
          } else if (first >= 0xc0 && first < 0xe0 && index + 1 < bytes.length) {
            const code = ((first & 0x1f) << 6) | (bytes[index + 1] & 0x3f)
            result += String.fromCharCode(code)
            index += 2
          } else if (first >= 0xe0 && first < 0xf0 && index + 2 < bytes.length) {
            const code =
              ((first & 0x0f) << 12) |
              ((bytes[index + 1] & 0x3f) << 6) |
              (bytes[index + 2] & 0x3f)
            result += String.fromCharCode(code)
            index += 3
          } else if (first >= 0xf0 && first < 0xf8 && index + 3 < bytes.length) {
            let code =
              ((first & 0x07) << 18) |
              ((bytes[index + 1] & 0x3f) << 12) |
              ((bytes[index + 2] & 0x3f) << 6) |
              (bytes[index + 3] & 0x3f)
            code -= 0x10000
            result += String.fromCharCode(0xd800 + (code >> 10), 0xdc00 + (code & 0x3ff))
            index += 4
          } else {
            result += '\ufffd'
            index += 1
          }
        }
        return result
      }

      function toBytes(value) {
        if (typeof value === 'string') return utf8Encode(value)
        if (value === undefined || value === null) return []
        if (value instanceof Uint8Array) return Array.from(value)
        if (Array.isArray(value)) return value.slice()
        if (typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView(value)) {
          return Array.from(new Uint8Array(value.buffer, value.byteOffset, value.byteLength))
        }
        if (typeof ArrayBuffer !== 'undefined' && value instanceof ArrayBuffer) {
          return Array.from(new Uint8Array(value))
        }
        throw new TypeError('Unsupported buffer input: ' + typeof value)
      }

      function makeBuffer(bytes) {
        const buffer = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes)
        try {
          Object.defineProperty(buffer, 'toString', {
            configurable: true,
            writable: true,
            value: function (encoding) {
              return bufferToString(buffer, encoding)
            },
          })
        } catch (_) {
          // Some engine versions may not allow shadowing typed-array methods.
        }
        return buffer
      }

      function bufferFrom(value, encoding) {
        const normalized = String(encoding || 'utf8').toLowerCase()
        if (typeof value === 'string') {
          if (normalized === 'base64') {
            return makeBuffer(new Uint8Array(base64ToBytes(value)))
          }
          if (normalized === 'hex') {
            const clean = value.replace(/\s+/g, '')
            if (clean.length % 2 !== 0) throw new Error('Invalid hex input')
            const bytes = []
            for (let index = 0; index < clean.length; index += 2) {
              bytes.push(parseInt(clean.slice(index, index + 2), 16))
            }
            return makeBuffer(new Uint8Array(bytes))
          }
          if (normalized === 'binary' || normalized === 'latin1') {
            return makeBuffer(new Uint8Array(Array.from(value, (ch) => ch.charCodeAt(0) & 0xff)))
          }
          return makeBuffer(new Uint8Array(utf8Encode(value)))
        }
        if (typeof ArrayBuffer !== 'undefined' && value instanceof ArrayBuffer) {
          return makeBuffer(new Uint8Array(value.slice(0)))
        }
        if (typeof ArrayBuffer !== 'undefined' && ArrayBuffer.isView(value)) {
          return makeBuffer(
            new Uint8Array(value.buffer, value.byteOffset, value.byteLength).slice()
          )
        }
        if (Array.isArray(value)) return makeBuffer(new Uint8Array(value))
        throw new TypeError('Unsupported buffer input: ' + typeof value)
      }

      function bufferToString(buffer, format) {
        if (typeof buffer === 'string') return buffer
        const bytes = toBytes(buffer)
        const normalized = String(format || 'utf8').toLowerCase()
        if (normalized === 'hex') {
          return bytes.map((byte) => (byte & 0xff).toString(16).padStart(2, '0')).join('')
        }
        if (normalized === 'base64') return bytesToBase64(bytes)
        if (normalized === 'binary' || normalized === 'latin1') {
          return String.fromCharCode.apply(null, bytes)
        }
        return utf8Decode(bytes)
      }

      const requestCallbacks = Object.create(null)
      let nextRequestID = 1
      let requestHandler = null
      let inited = false
      let updateAlertSent = false

      const timerCallbacks = Object.create(null)
      let nextTimerID = 1

      function makeEventError(message) {
        return new Error(message)
      }

      function invokeTimer(id) {
        const timer = timerCallbacks[id]
        if (!timer) return
        if (!timer.interval) delete timerCallbacks[id]
        try {
          timer.callback.apply(undefined, timer.args)
        } catch (error) {
          bridge.log('error', String(error && error.message ? error.message : error))
        }
        if (timer.interval && timerCallbacks[id]) {
          bridge.scheduleTimer(id, timer.delay)
        }
      }

      function scheduleTimeout(callback, delay, repeat, args) {
        if (typeof callback !== 'function') throw new TypeError('Callback must be a function')
        const numericDelay = Number(delay)
        const wait = Number.isFinite(numericDelay) ? Math.max(0, numericDelay) : 0
        const id = nextTimerID++
        timerCallbacks[id] = {
          callback: callback,
          args: args,
          interval: repeat,
          delay: wait,
        }
        bridge.scheduleTimer(id, wait)
        return id
      }

      globalThis.setTimeout = function (callback, delay) {
        return scheduleTimeout(
          callback,
          delay,
          false,
          Array.prototype.slice.call(arguments, 2)
        )
      }
      globalThis.clearTimeout = function (id) {
        const timer = timerCallbacks[id]
        delete timerCallbacks[id]
        if (timer) bridge.cancelTimer(id)
      }
      globalThis.setInterval = function (callback, delay) {
        return scheduleTimeout(
          callback,
          delay,
          true,
          Array.prototype.slice.call(arguments, 2)
        )
      }
      globalThis.clearInterval = globalThis.clearTimeout

      if (typeof Promise.any !== 'function') {
        if (typeof AggregateError === 'undefined') {
          globalThis.AggregateError = function (errors, message) {
            const error = new Error(message || 'All promises were rejected')
            error.name = 'AggregateError'
            error.errors = errors || []
            return error
          }
        }
        Promise.any = function (iterable) {
          return new Promise((resolve, reject) => {
            const items = Array.from(iterable)
            if (items.length === 0) {
              reject(new AggregateError([], 'All promises were rejected'))
              return
            }
            const errors = new Array(items.length)
            let remaining = items.length
            items.forEach((item, index) => {
              Promise.resolve(item).then(resolve, (error) => {
                errors[index] = error
                remaining -= 1
                if (remaining === 0) {
                  reject(new AggregateError(errors, 'All promises were rejected'))
                }
              })
            })
          })
        }
      }

      const utils = {
        buffer: {
          from: function (value, encoding) {
            return bufferFrom(value, encoding)
          },
          bufToString: function (buffer, format) {
            return bufferToString(buffer, format)
          },
        },
        crypto: {
          md5: function (value) {
            return bridge.md5(String(value))
          },
          aesEncrypt: function (buffer, mode, key, iv) {
            const normalizedMode = String(mode || '').toLowerCase()
            const modeName = normalizedMode.indexOf('ecb') >= 0 ? 'ecb' : 'cbc'
            const output = bridge.aesEncrypt(
              bytesToBase64(toBytes(buffer)),
              modeName,
              bytesToBase64(toBytes(key)),
              bytesToBase64(toBytes(iv))
            )
            if (!output) throw new Error('AES encryption failed')
            return makeBuffer(new Uint8Array(base64ToBytes(output)))
          },
          rsaEncrypt: function (buffer, key) {
            if (typeof key !== 'string') throw new TypeError('RSA key must be a string')
            const output = bridge.rsaEncrypt(bytesToBase64(toBytes(buffer)), key)
            if (!output) throw new Error('RSA encryption failed')
            return makeBuffer(new Uint8Array(base64ToBytes(output)))
          },
          randomBytes: function (size) {
            const count = Math.max(0, Number(size) || 0)
            return makeBuffer(new Uint8Array(base64ToBytes(bridge.randomBytes(count))))
          },
        },
      }

      const EVENT_NAMES = {
        request: 'request',
        inited: 'inited',
        updateAlert: 'updateAlert',
      }

      const lx = {
        EVENT_NAMES: EVENT_NAMES,
        request: function (url, options, callback) {
          if (typeof options === 'function') {
            callback = options
            options = {}
          }
          options = options || {}
          if (typeof callback !== 'function') callback = function () {}
          const id = nextRequestID++
          requestCallbacks[id] = callback
          let optionsJSON = '{}'
          try {
            optionsJSON = JSON.stringify(options)
          } catch (error) {
            delete requestCallbacks[id]
            callback(error, null, null)
            return function () {}
          }
          try {
            bridge.startRequest(id, String(url), optionsJSON)
          } catch (error) {
            delete requestCallbacks[id]
            throw error
          }
          return function () {
            delete requestCallbacks[id]
            bridge.cancelRequest(id)
          }
        },
        on: function (eventName, handler) {
          if (eventName !== EVENT_NAMES.request) {
            return Promise.reject(makeEventError('Unsupported event: ' + eventName))
          }
          if (typeof handler !== 'function') {
            return Promise.reject(makeEventError('Event handler must be a function'))
          }
          requestHandler = handler
          return Promise.resolve()
        },
        send: function (eventName, data) {
          return new Promise((resolve, reject) => {
            if (eventName !== EVENT_NAMES.inited && eventName !== EVENT_NAMES.updateAlert) {
              reject(makeEventError('Unsupported event: ' + eventName))
              return
            }
            if (eventName === EVENT_NAMES.inited) {
              if (inited) {
                reject(makeEventError('Script is already initialized'))
                return
              }
              inited = true
            }
            if (eventName === EVENT_NAMES.updateAlert) {
              if (updateAlertSent) {
                reject(makeEventError('Update alert can only be shown once'))
                return
              }
              updateAlertSent = true
            }
            let payload = 'null'
            try {
              payload = JSON.stringify(data === undefined ? null : data)
            } catch (error) {
              reject(error)
              return
            }
            try {
              bridge.receiveEvent(eventName, payload)
              resolve()
            } catch (error) {
              reject(error)
            }
          })
        },
        utils: utils,
        version: '2.0.0',
        env: 'mobile',
        currentScriptInfo: metadata,
      }

      globalThis.__lxDeliverResponse = function (id, errorMessage, responseJSON) {
        const callback = requestCallbacks[id]
        delete requestCallbacks[id]
        if (!callback) return
        if (errorMessage) {
          try {
            callback(new Error(String(errorMessage)), null, null)
          } catch (error) {
            bridge.log('error', String(error && error.message ? error.message : error))
          }
          return
        }
        let response
        try {
          response = JSON.parse(responseJSON)
        } catch (error) {
          try {
            callback(error, null, null)
          } catch (_) {}
          return
        }
        try {
          callback(null, response, response && response.body)
        } catch (error) {
          bridge.log('error', String(error && error.message ? error.message : error))
        }
      }

      globalThis.__lxInvokeRequest = function (id, payloadJSON) {
        if (typeof requestHandler !== 'function') {
          bridge.rejectRequest(id, 'Script did not register a request handler')
          return
        }
        let payload
        try {
          payload = JSON.parse(payloadJSON)
        } catch (error) {
          bridge.rejectRequest(id, 'Invalid request payload')
          return
        }
        let result
        try {
          result = requestHandler(payload)
        } catch (error) {
          bridge.rejectRequest(id, String(error && error.message ? error.message : error))
          return
        }
        Promise.resolve(result).then(
          function (value) {
            let json
            try {
              json = JSON.stringify(value === undefined ? null : value)
            } catch (error) {
              bridge.rejectRequest(id, 'Handler result is not serializable')
              return
            }
            bridge.resolveRequest(id, json)
          },
          function (error) {
            bridge.rejectRequest(id, String(error && error.message ? error.message : error))
          }
        )
      }

      globalThis.__lxRunTimer = function (id) {
        invokeTimer(id)
      }

      const consoleObject = {
        log: function () {
          bridge.log('log', Array.prototype.map.call(arguments, String).join(' '))
        },
        info: function () {
          bridge.log('info', Array.prototype.map.call(arguments, String).join(' '))
        },
        debug: function () {
          bridge.log('debug', Array.prototype.map.call(arguments, String).join(' '))
        },
        warn: function () {
          bridge.log('warn', Array.prototype.map.call(arguments, String).join(' '))
        },
        error: function () {
          bridge.log('error', Array.prototype.map.call(arguments, String).join(' '))
        },
      }
      globalThis.console = consoleObject

      globalThis.Buffer = {
        from: function (value, encoding) {
          return bufferFrom(value, encoding)
        },
        isBuffer: function (value) {
          return value instanceof Uint8Array
        },
        alloc: function (size) {
          return makeBuffer(new Uint8Array(Math.max(0, Number(size) || 0)))
        },
        concat: function (list) {
          const items = Array.from(list || []).map(function (item) {
            return item instanceof Uint8Array ? item : bufferFrom(item)
          })
          let total = 0
          items.forEach(function (item) {
            total += item.length
          })
          const merged = new Uint8Array(total)
          let offset = 0
          items.forEach(function (item) {
            merged.set(item, offset)
            offset += item.length
          })
          return makeBuffer(merged)
        },
      }

      globalThis.atob = function (value) {
        return String.fromCharCode.apply(null, base64ToBytes(value))
      }
      globalThis.btoa = function (value) {
        const bytes = []
        const text = String(value)
        for (let index = 0; index < text.length; index += 1) {
          bytes.push(text.charCodeAt(index) & 0xff)
        }
        return bytesToBase64(bytes)
      }

      if (typeof TextEncoder === 'undefined') {
        globalThis.TextEncoder = function TextEncoder() {}
        globalThis.TextEncoder.prototype.encode = function (value) {
          return new Uint8Array(utf8Encode(value))
        }
      }
      if (typeof TextDecoder === 'undefined') {
        globalThis.TextDecoder = function TextDecoder() {}
        globalThis.TextDecoder.prototype.decode = function (value) {
          return utf8Decode(value instanceof Uint8Array ? Array.from(value) : toBytes(value))
        }
      }

      globalThis.lx = lx
    })()
    """#
}
