"use strict";
"require form";
"require baseclass";
"require uci";
"require view.loghorizon.local_devices as localDevices";
"require view.loghorizon.main as main";

function create({
  UCI_PACKAGE,
  valuesToText,
  getConfigListValues,
  writeListOption,
  configureTextareaOption,
}) {
  function addDynamicConditionField(section, config) {
    const o = section.taboption("conditions", form.DynamicList, config.key, config.label, config.description);

    o.modalonly = true;
    if (config.placeholder) {
      o.placeholder = config.placeholder;
    }
    if (config.dynamicValidate) {
      o.validate = config.dynamicValidate;
    }

    o.load = function (section_id) {
      const values = getConfigListValues(section_id, config.key);
      if (values.length) {
        return values;
      }

      const legacyText = uci.get(UCI_PACKAGE, section_id, `${config.key}_text`);
      return legacyText ? main.parseValueList(legacyText) : [];
    };

    o.write = function (section_id, value) {
      writeListOption(section_id, config.key, value);
      uci.unset(UCI_PACKAGE, section_id, `${config.key}_text`);
      uci.unset(UCI_PACKAGE, section_id, `${config.key}_text_mode`);
    };

    return o;
  }

  function addLocalDeviceSubnetDynamicField(section, config) {
    const o = section.taboption("conditions", form.DynamicList, config.key, config.label, config.description);

    o.modalonly = true;
    o.placeholder = _("Device or IP");
    o.validate = function (_section_id, value) {
      if (!value || value.length === 0) {
        return true;
      }

      const validation = main.validateSubnet(value);
      return validation.valid ? true : validation.message;
    };
    o.load = function (section_id) {
      const values = getConfigListValues(section_id, config.key);
      if (values.length) {
        return values;
      }

      const legacyText = uci.get(UCI_PACKAGE, section_id, `${config.key}_text`);
      return legacyText ? main.parseValueList(legacyText) : [];
    };
    o.write = function (section_id, value) {
      writeListOption(section_id, config.key, value);
      uci.unset(UCI_PACKAGE, section_id, `${config.key}_text`);
      uci.unset(UCI_PACKAGE, section_id, `${config.key}_text_mode`);
    };
    o.renderWidget = function (section_id, _option_index, cfgvalue) {
      return localDevices.createLocalDeviceDynamicListWidget(this, section_id, cfgvalue);
    };

    return o;
  }

  function addTextConditionField(section, config) {
    const optionName = config.optionName || `${config.key}_text`;
    const legacyTextOptionName = config.legacyTextOptionName || `${config.key}_text`;
    const o = section.taboption("conditions", form.TextValue, optionName, config.label, config.description);

    o.rows = 8;
    o.wrap = "soft";
    o.textarea = true;
    o.modalonly = true;
    if (config.textAnalyze) {
      o.validate = function (_section_id, value) {
        const analysis = config.textAnalyze(value);
        return analysis.valid ? true : analysis.message;
      };
    } else if (config.textValidate) {
      o.validate = config.textValidate;
    }
    configureTextareaOption(o, config.textAnalyze);

    o.load = function (section_id) {
      if (typeof config.loadText === "function") {
        return config.loadText(section_id);
      }

      const textValue =
        uci.get(UCI_PACKAGE, section_id, optionName) ||
        uci.get(UCI_PACKAGE, section_id, legacyTextOptionName);
      if (textValue) {
        return valuesToText(textValue);
      }

      return valuesToText(uci.get(UCI_PACKAGE, section_id, config.key));
    };

    o.write = function (section_id, value) {
      const normalized = value ? `${value}`.trim() : "";

      if (normalized.length) {
        uci.set(UCI_PACKAGE, section_id, optionName, normalized);
      } else {
        uci.unset(UCI_PACKAGE, section_id, optionName);
      }

      if (config.key !== optionName) {
        uci.unset(UCI_PACKAGE, section_id, config.key);
      }
      if (legacyTextOptionName !== optionName) {
        uci.unset(UCI_PACKAGE, section_id, legacyTextOptionName);
      }
      uci.unset(UCI_PACKAGE, section_id, `${config.key}_text_mode`);

      if (typeof config.afterWrite === "function") {
        config.afterWrite(section_id);
      }
    };

    return o;
  }

  return {
    addDynamicConditionField,
    addLocalDeviceSubnetDynamicField,
    addTextConditionField,
  };
}

return baseclass.extend({ create });
