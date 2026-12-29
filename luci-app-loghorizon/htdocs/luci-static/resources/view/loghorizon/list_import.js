"use strict";
"require baseclass";
"require uci";
"require view.loghorizon.main as main";

function create({
  UCI_PACKAGE,
  getConfigListValues,
  getValidationHeaderText,
  getDuplicateValueText,
  addAnnotationIssue,
  finalizeAnnotations,
}) {
  function validateRegex(_section_id, value) {
    if (!value || !value.length) {
      return true;
    }

    try {
      new RegExp(value);
      return true;
    } catch (_error) {
      return _("Invalid regular expression");
    }
  }

  function validateKeyword(_section_id, value) {
    if (!value || !value.length) {
      return true;
    }

    if (/[,\s]/.test(value)) {
      return _("Keyword must not contain spaces or commas");
    }

    return true;
  }

  function parseCommentAwareListTokens(value) {
    const text = value ? `${value}` : "";
    const tokens = [];
    const lines = text.split(/\r\n|\r|\n/);
    const newlines = text.match(/\r\n|\r|\n/g) || [];
    let offset = 0;

    lines.forEach((line, index) => {
      const hashIndex = line.indexOf("#");
      const slashIndex = line.indexOf("//");
      let commentIndex = -1;

      if (hashIndex >= 0 && slashIndex >= 0) {
        commentIndex = Math.min(hashIndex, slashIndex);
      } else if (hashIndex >= 0) {
        commentIndex = hashIndex;
      } else if (slashIndex >= 0) {
        commentIndex = slashIndex;
      }

      const source = commentIndex >= 0 ? line.slice(0, commentIndex) : line;
      const matcher = /[^,\s]+/g;
      let match;

      while ((match = matcher.exec(source)) !== null) {
        tokens.push({
          value: match[0],
          start: offset + match.index,
          end: offset + match.index + match[0].length,
        });
      }

      offset += line.length + (newlines[index] ? newlines[index].length : 0);
    });

    return tokens;
  }

  function analyzeTextListValue(value, validateItem, emptyMessage, options = {}) {
    const text = value ? `${value}` : "";
    if (!text.length) {
      return { valid: true, message: "", annotations: [] };
    }

    const tokens = parseCommentAwareListTokens(text);
    if (!tokens.length) {
      return { valid: false, message: emptyMessage, annotations: [] };
    }

    const duplicateMessage = options.duplicateMessage || getDuplicateValueText();
    const annotationMap = new Map();
    const errors = [];
    const seen = new Set();

    tokens.forEach((token) => {
      if (typeof validateItem === "function") {
        const validation = validateItem(token.value);
        if (!validation.valid) {
          errors.push(`${token.value}: ${validation.message}`);
          addAnnotationIssue(annotationMap, token, validation.message);
        }
      }

      const normalized = options.normalizeDuplicateValue
        ? options.normalizeDuplicateValue(token.value)
        : token.value;

      if (!normalized) {
        return;
      }

      if (seen.has(normalized)) {
        errors.push(`${token.value}: ${duplicateMessage}`);
        addAnnotationIssue(annotationMap, token, duplicateMessage);
        return;
      }

      seen.add(normalized);
    });

    if (!errors.length) {
      return { valid: true, message: "", annotations: [] };
    }

    return {
      valid: false,
      message: [getValidationHeaderText(), ...errors].join("\n"),
      annotations: finalizeAnnotations(annotationMap),
    };
  }

  function analyzeDomainSuffixText(value) {
    const validateDomainCondition = (domain) => {
      const normalized = `${domain || ""}`.trim();
      if (normalized.includes("/")) {
        return { valid: false, message: _("Invalid domain address") };
      }

      return main.validateDomain(normalized, true);
    };

    return analyzeTextListValue(
      value,
      (item) => {
        const colonIndex = item.indexOf(":");
        const prefix = colonIndex > 0 ? item.slice(0, colonIndex) : "";
        const body = colonIndex > 0 ? item.slice(colonIndex + 1) : item;

        if (!prefix) {
          return validateDomainCondition(body);
        }

        if (!["full", "keyword", "regex"].includes(prefix)) {
          return {
            valid: false,
            message: _("Allowed domain prefixes are full:, keyword:, and regex:"),
          };
        }

        if (!body.length) {
          return { valid: false, message: _("Value cannot be empty") };
        }

        if (prefix === "full") {
          return validateDomainCondition(body);
        }

        if (prefix === "keyword") {
          const validation = validateKeyword(null, body);
          return validation === true
            ? { valid: true, message: _("Valid") }
            : { valid: false, message: validation };
        }

        if (/[,\s]/.test(body)) {
          return {
            valid: false,
            message: _("Regular expression must not contain spaces or commas"),
          };
        }

        const validation = validateRegex(null, body);
        return validation === true
          ? { valid: true, message: _("Valid") }
          : { valid: false, message: validation };
      },
      _("At least one valid domain must be specified."),
      {
        normalizeDuplicateValue: (item) => `${item}`.toLowerCase(),
      },
    );
  }

  function domainValuesWithPrefix(section_id, key, prefix) {
    return getConfigListValues(section_id, key).map((value) => (prefix ? `${prefix}:${value}` : value));
  }

  function domainTextValuesWithPrefix(section_id, key, prefix) {
    const legacyText = uci.get(UCI_PACKAGE, section_id, `${key}_text`);
    if (!legacyText) {
      return [];
    }

    return main.parseValueList(legacyText).map((value) => (prefix ? `${prefix}:${value}` : value));
  }

  function uniqueDomainTextValues(values) {
    const seen = new Set();

    return values.filter((value) => {
      const key = `${value}`.toLowerCase();
      if (!key || seen.has(key)) {
        return false;
      }

      seen.add(key);
      return true;
    });
  }

  function appendUniqueDomainTextValues(textValue, values) {
    const originalText = typeof textValue === "string" ? textValue : "";
    const seen = new Set(main.parseValueList(originalText).map((value) => `${value}`.toLowerCase()));
    const additions = uniqueDomainTextValues(values).filter((value) => {
      const key = `${value}`.toLowerCase();
      if (!key || seen.has(key)) {
        return false;
      }

      seen.add(key);
      return true;
    });

    if (!additions.length) {
      return originalText;
    }

    const base = originalText.replace(/\s+$/, "");
    return [base, ...additions].filter(Boolean).join("\n");
  }

  function loadCombinedDomainText(section_id) {
    const textValue =
      uci.get(UCI_PACKAGE, section_id, "domain") || uci.get(UCI_PACKAGE, section_id, "domain_suffix_text");
    const values = [
      ...domainValuesWithPrefix(section_id, "domain_suffix", ""),
      ...domainValuesWithPrefix(section_id, "domain_keyword", "keyword"),
      ...domainValuesWithPrefix(section_id, "domain_regex", "regex"),
      ...domainTextValuesWithPrefix(section_id, "domain_suffix", ""),
      ...domainTextValuesWithPrefix(section_id, "domain", "full"),
      ...domainTextValuesWithPrefix(section_id, "domain_keyword", "keyword"),
      ...domainTextValuesWithPrefix(section_id, "domain_regex", "regex"),
    ];

    return appendUniqueDomainTextValues(textValue, values);
  }

  function analyzeIpCidrText(value) {
    return analyzeTextListValue(
      value,
      (item) => main.validateSubnet(item),
      _("At least one valid IP or subnet must be specified."),
      {
        normalizeDuplicateValue: (item) => `${item}`.trim(),
      },
    );
  }

  function validatePortCondition(_section_id, value) {
    const normalized = value ? `${value}`.trim() : "";

    if (!normalized.length) {
      return true;
    }

    const parts = normalized.split(/[\s,]+/).filter(Boolean);
    if (!parts.length) {
      return _("Invalid port or range. Use 80 or 1000-2000");
    }

    for (const part of parts) {
      const match = part.match(/^(\d+)(?:-(\d+))?$/);
      if (!match) {
        return _("Invalid port or range. Use 80 or 1000-2000");
      }

      const start = Number.parseInt(match[1], 10);
      const end = match[2] ? Number.parseInt(match[2], 10) : start;

      if (start < 1 || start > 65535 || end < 1 || end > 65535) {
        return _("Port must be between 1 and 65535");
      }

      if (start > end) {
        return _("Port range start must be less than or equal to end");
      }
    }

    return true;
  }

  return {
    validateRegex,
    analyzeDomainSuffixText,
    loadCombinedDomainText,
    analyzeIpCidrText,
    validatePortCondition,
  };
}

return baseclass.extend({ create });
