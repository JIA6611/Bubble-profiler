// BubbleScope Phase 1 - minimal strict JSON parser for benchmark configs.
//
// Supports objects, arrays, strings (including \uXXXX and surrogate pairs),
// numbers, booleans, and null. Duplicate object keys are rejected. This is
// intentionally small: the runner only consumes bubblescope.benchmark_config.v1
// and must fail closed on malformed input.

#ifndef BUBBLESCOPE_PHASE1_JSON_PARSER_H_
#define BUBBLESCOPE_PHASE1_JSON_PARSER_H_

#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <map>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace bubblescope {
namespace phase1 {
namespace json {

class Value {
 public:
  enum class Type { kNull, kBool, kNumber, kString, kArray, kObject };

  Value() = default;

  Type type() const { return type_; }
  bool is_null() const { return type_ == Type::kNull; }
  bool is_bool() const { return type_ == Type::kBool; }
  bool is_number() const { return type_ == Type::kNumber; }
  bool is_string() const { return type_ == Type::kString; }
  bool is_array() const { return type_ == Type::kArray; }
  bool is_object() const { return type_ == Type::kObject; }

  bool as_bool(bool fallback = false) const {
    return type_ == Type::kBool ? bool_ : fallback;
  }
  double as_number(double fallback = 0.0) const {
    return type_ == Type::kNumber ? number_ : fallback;
  }
  const std::string& as_string() const {
    static const std::string empty;
    return type_ == Type::kString ? string_ : empty;
  }
  const std::vector<Value>& array() const { return array_; }

  bool contains(const std::string& key) const {
    return type_ == Type::kObject && object_.find(key) != object_.end();
  }
  const Value& at(const std::string& key) const {
    static const Value null_value;
    if (type_ != Type::kObject) return null_value;
    const auto it = object_.find(key);
    return it == object_.end() ? null_value : it->second;
  }

  static Value parse(const std::string& text, std::string* error);

 private:
  friend class Parser;
  Type type_ = Type::kNull;
  bool bool_ = false;
  double number_ = 0.0;
  std::string string_;
  std::vector<Value> array_;
  std::map<std::string, Value> object_;
};

class Parser {
 public:
  explicit Parser(const std::string& text) : text_(text) {}

  Value parse_document() {
    skip_whitespace();
    Value root = parse_value(0);
    skip_whitespace();
    if (pos_ != text_.size()) {
      fail("trailing characters after JSON document");
    }
    return root;
  }

  const std::string& error() const { return error_; }

 private:
  static constexpr int kMaxDepth = 64;

  void fail(const std::string& message) {
    if (error_.empty()) {
      error_ = message + " at byte " + std::to_string(pos_);
    }
    throw std::runtime_error(error_);
  }

  void skip_whitespace() {
    while (pos_ < text_.size()) {
      const char c = text_[pos_];
      if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
        ++pos_;
      } else {
        break;
      }
    }
  }

  bool consume(char expected) {
    if (pos_ < text_.size() && text_[pos_] == expected) {
      ++pos_;
      return true;
    }
    return false;
  }

  void expect(char expected, const char* what) {
    if (!consume(expected)) {
      fail(std::string("expected ") + what);
    }
  }

  Value parse_value(int depth) {
    if (depth > kMaxDepth) fail("maximum nesting depth exceeded");
    skip_whitespace();
    if (pos_ >= text_.size()) fail("unexpected end of input");
    const char c = text_[pos_];
    if (c == '{') return parse_object(depth);
    if (c == '[') return parse_array(depth);
    if (c == '"') {
      Value value;
      value.type_ = Value::Type::kString;
      value.string_ = parse_string();
      return value;
    }
    if (c == 't') return parse_literal("true", Value::Type::kBool, true);
    if (c == 'f') return parse_literal("false", Value::Type::kBool, false);
    if (c == 'n') return parse_literal("null", Value::Type::kNull, false);
    if (c == '-' || (c >= '0' && c <= '9')) return parse_number();
    fail("unexpected character");
    return Value();
  }

  Value parse_literal(const char* literal, Value::Type type, bool bool_value) {
    const std::string expected(literal);
    if (text_.compare(pos_, expected.size(), expected) != 0) {
      fail("invalid literal");
    }
    pos_ += expected.size();
    Value value;
    value.type_ = type;
    value.bool_ = bool_value;
    return value;
  }

  Value parse_number() {
    const size_t start = pos_;
    if (consume('-')) {
      // sign consumed
    }
    if (pos_ >= text_.size() || text_[pos_] < '0' || text_[pos_] > '9') {
      fail("invalid number");
    }
    if (text_[pos_] == '0') {
      ++pos_;
    } else {
      while (pos_ < text_.size() && text_[pos_] >= '0' && text_[pos_] <= '9') {
        ++pos_;
      }
    }
    if (pos_ < text_.size() && text_[pos_] == '.') {
      ++pos_;
      if (pos_ >= text_.size() || text_[pos_] < '0' || text_[pos_] > '9') {
        fail("invalid fraction");
      }
      while (pos_ < text_.size() && text_[pos_] >= '0' && text_[pos_] <= '9') {
        ++pos_;
      }
    }
    if (pos_ < text_.size() && (text_[pos_] == 'e' || text_[pos_] == 'E')) {
      ++pos_;
      if (pos_ < text_.size() && (text_[pos_] == '+' || text_[pos_] == '-')) {
        ++pos_;
      }
      if (pos_ >= text_.size() || text_[pos_] < '0' || text_[pos_] > '9') {
        fail("invalid exponent");
      }
      while (pos_ < text_.size() && text_[pos_] >= '0' && text_[pos_] <= '9') {
        ++pos_;
      }
    }
    const std::string token = text_.substr(start, pos_ - start);
    char* end = nullptr;
    const double parsed = std::strtod(token.c_str(), &end);
    if (end == token.c_str() || *end != '\0') fail("invalid number");
    Value value;
    value.type_ = Value::Type::kNumber;
    value.number_ = parsed;
    return value;
  }

  static void append_utf8(std::string* out, uint32_t code_point) {
    if (code_point <= 0x7F) {
      *out += static_cast<char>(code_point);
    } else if (code_point <= 0x7FF) {
      *out += static_cast<char>(0xC0 | (code_point >> 6));
      *out += static_cast<char>(0x80 | (code_point & 0x3F));
    } else if (code_point <= 0xFFFF) {
      *out += static_cast<char>(0xE0 | (code_point >> 12));
      *out += static_cast<char>(0x80 | ((code_point >> 6) & 0x3F));
      *out += static_cast<char>(0x80 | (code_point & 0x3F));
    } else {
      *out += static_cast<char>(0xF0 | (code_point >> 18));
      *out += static_cast<char>(0x80 | ((code_point >> 12) & 0x3F));
      *out += static_cast<char>(0x80 | ((code_point >> 6) & 0x3F));
      *out += static_cast<char>(0x80 | (code_point & 0x3F));
    }
  }

  uint32_t parse_hex4() {
    if (pos_ + 4 > text_.size()) fail("truncated unicode escape");
    uint32_t value = 0;
    for (int i = 0; i < 4; ++i) {
      const char c = text_[pos_++];
      value <<= 4;
      if (c >= '0' && c <= '9') {
        value |= static_cast<uint32_t>(c - '0');
      } else if (c >= 'a' && c <= 'f') {
        value |= static_cast<uint32_t>(c - 'a' + 10);
      } else if (c >= 'A' && c <= 'F') {
        value |= static_cast<uint32_t>(c - 'A' + 10);
      } else {
        fail("invalid unicode escape");
      }
    }
    return value;
  }

  std::string parse_string() {
    expect('"', "'\"'");
    std::string out;
    while (true) {
      if (pos_ >= text_.size()) fail("unterminated string");
      const char c = text_[pos_++];
      if (c == '"') break;
      if (static_cast<unsigned char>(c) < 0x20) fail("control character in string");
      if (c != '\\') {
        out += c;
        continue;
      }
      if (pos_ >= text_.size()) fail("unterminated escape");
      const char escape = text_[pos_++];
      switch (escape) {
        case '"': out += '"'; break;
        case '\\': out += '\\'; break;
        case '/': out += '/'; break;
        case 'b': out += '\b'; break;
        case 'f': out += '\f'; break;
        case 'n': out += '\n'; break;
        case 'r': out += '\r'; break;
        case 't': out += '\t'; break;
        case 'u': {
          uint32_t code = parse_hex4();
          if (code >= 0xD800 && code <= 0xDBFF) {
            if (pos_ + 2 > text_.size() || text_[pos_] != '\\' ||
                text_[pos_ + 1] != 'u') {
              fail("unpaired high surrogate");
            }
            pos_ += 2;
            const uint32_t low = parse_hex4();
            if (low < 0xDC00 || low > 0xDFFF) fail("invalid low surrogate");
            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
          } else if (code >= 0xDC00 && code <= 0xDFFF) {
            fail("unpaired low surrogate");
          }
          append_utf8(&out, code);
          break;
        }
        default:
          fail("invalid escape");
      }
    }
    return out;
  }

  Value parse_array(int depth) {
    expect('[', "'['");
    Value value;
    value.type_ = Value::Type::kArray;
    skip_whitespace();
    if (consume(']')) return value;
    while (true) {
      value.array_.push_back(parse_value(depth + 1));
      skip_whitespace();
      if (consume(']')) break;
      expect(',', "','");
      skip_whitespace();
    }
    return value;
  }

  Value parse_object(int depth) {
    expect('{', "'{'");
    Value value;
    value.type_ = Value::Type::kObject;
    skip_whitespace();
    if (consume('}')) return value;
    while (true) {
      skip_whitespace();
      if (pos_ >= text_.size() || text_[pos_] != '"') fail("expected object key");
      const std::string key = parse_string();
      if (value.object_.find(key) != value.object_.end()) {
        fail("duplicate object key: " + key);
      }
      skip_whitespace();
      expect(':', "':'");
      Value item = parse_value(depth + 1);
      value.object_.emplace(key, std::move(item));
      skip_whitespace();
      if (consume('}')) break;
      expect(',', "','");
      skip_whitespace();
    }
    return value;
  }

  const std::string& text_;
  size_t pos_ = 0;
  std::string error_;
};

inline Value Value::parse(const std::string& text, std::string* error) {
  Parser parser(text);
  try {
    return parser.parse_document();
  } catch (const std::exception& exception) {
    if (error != nullptr) *error = exception.what();
    return Value();
  }
}

}  // namespace json
}  // namespace phase1
}  // namespace bubblescope

#endif  // BUBBLESCOPE_PHASE1_JSON_PARSER_H_
