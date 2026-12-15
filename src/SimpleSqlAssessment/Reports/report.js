(() => {
  "use strict";
  const data = JSON.parse(document.getElementById("ssa-data").textContent);
  const own = (object, key) => object != null && Object.prototype.hasOwnProperty.call(object, key);
  const value = (object, key, fallback = null) => own(object, key) ? object[key] : fallback;
  const array = input => Array.isArray(input) ? input.filter(item => item != null) : [];
  const text = input => input == null || input === "" ? "Not available" :
    typeof input === "object" ? JSON.stringify(input, null, 2) : String(input);
  const targetNames = { SqlDatabase: "Azure SQL Database", ManagedInstance: "Azure SQL Managed Instance", SqlVm: "SQL Server on Azure VM" };
  const targets = Object.keys(targetNames);
  const findings = array(data.Findings);
  const evaluations = array(data.RuleEvaluations);
  const recommendations = array(data.Recommendations);
  const prices = array(data.Prices);
  const performance = data.Performance || {};
  const configuration = data.Configuration || {};
  const inventory = data.Inventory;
  const databases = array(data.Databases).length ? array(data.Databases) :
    Array.isArray(inventory) ? array(inventory) : array(value(inventory, "Databases", value(data.Source, "Databases", [])));
  const byId = id => document.getElementById(id);
  function element(tag, content, className) {
    const node = document.createElement(tag);
    if (content != null) node.textContent = text(content);
    if (className) node.className = className;
    return node;
  }
  function empty(parent, message) { parent.append(element("p", message, "empty")); }
  function badge(status) {
    const kind = /^(Issue|Error|Blocked|NotReady|Unavailable|NoFit)$/.test(status) ? "danger" :
      /^(Warning|ReadyWithWarnings|Unknown|NeedsReview|Partial|Pending|Running|Interrupted|FailedResumable)$/.test(status) ? "warning" :
        /^(Pass|Ready|Complete|Completed|Compatible)$/.test(status) ? "success" : "";
    const labels = { NotReady: "Changes required", Blocked: "Changes required", ReadyWithWarnings: "Ready with warnings",
      Unknown: "Review required", NeedsReview: "Review required", Compatible: "Ready", NotEligible: "Not eligible" };
    const node = element("span", labels[status] || status, "badge " + kind);
    node.dataset.status = status;
    return node;
  }
  function facts(parent, entries) {
    const dl = element("dl", null, "facts");
    entries.forEach(([label, content]) => { dl.append(element("dt", label), element("dd", content)); });
    parent.append(dl);
  }
  function detail(parent, title, content) {
    if (content == null || (Array.isArray(content) && !content.length)) return;
    const container = element("details");
    container.append(element("summary", title), element("pre", content));
    parent.append(container);
  }
  function documentation(url) {
    const span = element("span");
    if (typeof url !== "string" || !url) { span.textContent = "Not supplied"; return span; }
    try {
      const parsed = new URL(url);
      if (parsed.protocol !== "https:" || parsed.username || parsed.password ||
        !["learn.microsoft.com", "docs.microsoft.com", "support.microsoft.com"].includes(parsed.hostname.toLowerCase()) ||
        (parsed.port && parsed.port !== "443")) throw new Error("Not an approved documentation URL");
      const link = element("a", "Microsoft documentation");
      link.href = parsed.href;
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      return link;
    } catch (_) {
      span.textContent = "Documentation URL not permitted";
      return span;
    }
  }
  function money(amount, currency) {
    if (typeof amount !== "number" || !Number.isFinite(amount)) return "Not available";
    return amount.toLocaleString(undefined, { maximumFractionDigits: 2, minimumFractionDigits: 2 }) + " " + text(currency);
  }
  function table(parent, rows, columns, caption, sortable = false) {
    if (!rows.length) { empty(parent, "No rows available for this view."); return; }
    const wrap = element("div", null, "table-wrap");
    wrap.tabIndex = 0;
    wrap.setAttribute("role", "region");
    wrap.setAttribute("aria-label", caption + " (scroll horizontally if needed)");
    const grid = element("table");
    grid.append(element("caption", caption));
    const head = element("thead");
    const heading = element("tr");
    const body = element("tbody");
    let sortKey = null, ascending = true;
    function draw() {
      body.replaceChildren();
      const ordered = rows.slice();
      if (sortKey) {
        ordered.sort((a, b) => {
          const left = value(a, sortKey), right = value(b, sortKey);
          if (left == null && right == null) return 0;
          if (left == null) return 1;
          if (right == null) return -1;
          const result = typeof left === "number" && typeof right === "number" ? left - right :
            text(left).localeCompare(text(right), undefined, { numeric: true, sensitivity: "base" });
          return ascending ? result : -result;
        });
      }
      ordered.forEach(row => {
        const tr = element("tr");
        if (row.Target) tr.dataset.target = row.Target;
        if (row.rec) tr.dataset.recommendationId = row.rec.RecommendationId;
        columns.forEach(column => {
          const td = element("td");
          if (column.render) td.append(column.render(row));
          else td.textContent = text(value(row, column.key));
          tr.append(td);
        });
        body.append(tr);
      });
      Array.from(heading.children).forEach((th, index) => {
        const active = columns[index].key === sortKey;
        th.setAttribute("aria-sort", active ? (ascending ? "ascending" : "descending") : "none");
      });
    }
    columns.forEach(column => {
      const th = element("th");
      th.scope = "col";
      if (sortable && column.key) {
        const button = element("button", column.label);
        button.type = "button";
        button.setAttribute("aria-label", "Sort by " + column.label);
        button.addEventListener("click", () => {
          ascending = sortKey === column.key ? !ascending : true;
          sortKey = column.key;
          draw();
        });
        th.append(button);
      } else th.textContent = column.label;
      heading.append(th);
    });
    head.append(heading);
    grid.append(head, body);
    wrap.append(grid);
    parent.append(wrap);
    draw();
    return grid;
  }
  const columns = keys => keys.map(key => ({ key, label: key.replace(/([a-z])([A-Z])/g, "$1 $2") }));
  const docColumn = { key: "SourceUrl", label: "Documentation", render: row => documentation(row.SourceUrl) };
  function filteredTable(prefix, rows, columnDefinitions, statusFor) {
    const container = byId(prefix + "-filters");
    const controls = {};
    const definitions = [["Target", "Target"], ["Database", "Database"], ["Category", "Severity"], ["RuleId", "Rule"], ["Status", "Evaluation status"]];
    definitions.forEach(([key, labelText]) => {
      const label = element("label", labelText);
      const select = element("select");
      select.id = prefix + "-filter-" + key.toLowerCase();
      label.htmlFor = select.id;
      const all = element("option", "All " + labelText.toLowerCase());
      all.value = "";
      select.append(all);
      const options = new Set(rows.map(row => key === "Status" ? statusFor(row) : value(row, key)).filter(item => item != null && item !== ""));
      if (key === "Target") targets.forEach(target => options.add(target));
      if (key === "Status") ["Pass", "Finding", "NotApplicable", "NeedsReview", "Error"].forEach(status => options.add(status));
      Array.from(options).sort().forEach(option => {
        const item = element("option", key === "Target" ? (targetNames[option] || option) : option);
        item.value = String(option);
        select.append(item);
      });
      controls[key] = select;
      label.append(select);
      container.append(label);
    });
    const label = element("label", "Search text");
    const search = element("input");
    search.id = prefix + "-filter-text";
    search.type = "search";
    label.htmlFor = search.id;
    label.append(search);
    const reset = element("button", "Reset filters");
    reset.type = "button";
    container.append(label, reset);
    const draw = () => {
      const query = search.value.trim().toLocaleLowerCase();
      const visible = rows.filter(row => Object.keys(controls).every(key => {
        const selected = controls[key].value;
        return !selected || String(key === "Status" ? statusFor(row) : value(row, key)) === selected;
      }) && (!query || JSON.stringify(row).toLocaleLowerCase().includes(query)));
      byId(prefix + "-count").textContent = visible.length + " of " + rows.length + " rows shown";
      const destination = byId(prefix + "-table");
      destination.replaceChildren();
      table(destination, visible, columnDefinitions, prefix === "findings" ? "Findings and remediation" : "Supplied rule evaluations", true);
    };
    Object.values(controls).forEach(control => control.addEventListener("change", draw));
    search.addEventListener("input", draw);
    reset.addEventListener("click", () => { Object.values(controls).forEach(control => { control.value = ""; }); search.value = ""; draw(); });
    draw();
    return { reset, draw };
  }

  const isAmount = amount => typeof amount === "number" && Number.isFinite(amount) && amount >= 0;
  const number = amount => isAmount(amount) ? amount.toLocaleString(undefined, { maximumFractionDigits: 1 }) : "Unavailable";
  const plural = (count, label) => count + " " + label + (count === 1 ? "" : "s");
  const humanize = name => name === "XpCmdshell" ? "xp_cmdshell" :
    text(name).replace(/^Supplemental\./, "").replace(/([a-z0-9])([A-Z])/g, "$1 $2");
  function duration(seconds) {
    if (!isAmount(seconds)) return "Unavailable";
    let remaining = Math.round(seconds);
    return [[86400, "d"], [3600, "h"], [60, "m"], [1, "s"]].map(([unit, suffix]) => {
      const count = Math.floor(remaining / unit);
      remaining %= unit;
      return count ? count + suffix : "";
    }).filter(Boolean).join(" ") || "0s";
  }
  function completeQuote(rec, scenario) {
    if (typeof rec.RecommendationId !== "string" || !rec.RecommendationId ||
      typeof configuration.Currency !== "string" || !configuration.Currency ||
      typeof configuration.Region !== "string" || !configuration.Region ||
      !isAmount(configuration.HoursPerMonth) || configuration.HoursPerMonth === 0) return null;
    return prices.filter(quote => quote.RecommendationId === rec.RecommendationId && quote.Scenario === scenario &&
      quote.Status === "Complete" && isAmount(quote.TotalMonthly) &&
      quote.Currency === configuration.Currency && quote.Region === configuration.Region &&
      quote.HoursPerMonth === configuration.HoursPerMonth)
      .sort((a, b) => a.TotalMonthly - b.TotalMonthly)[0] || null;
  }
  const sizingRows = [];
  targets.forEach(target => {
    const options = recommendations.filter(row => row.Target === target);
    const scopes = target === "SqlDatabase" ? Array.from(new Set([
      ...databases.map(row => row.Database || row.Name), ...options.map(row => row.Database)
    ].filter(Boolean))) : [""];
    scopes.forEach(scope => {
      const matches = options.filter(row => (row.Database || "") === scope);
      const sized = matches.filter(row => ["Sized", "Provisional", "Complete"].includes(row.Status));
      const quoted = sized.map(rec => ({ rec, payg: completeQuote(rec, "Payg") }))
        .filter(row => row.payg).sort((a, b) => a.payg.TotalMonthly - b.payg.TotalMonthly);
      const suggested = target === "SqlVm" ? quoted.find(row => row.payg.IsSuggested) : null;
      const smallest = sized.slice().sort((a, b) =>
        (a.VCores || Infinity) - (b.VCores || Infinity) || (a.MemoryGB || Infinity) - (b.MemoryGB || Infinity) ||
        text(a.CatalogId).localeCompare(text(b.CatalogId)))[0];
      const selected = suggested || quoted[0] || { rec: smallest || null, payg: null };
      sizingRows.push({ Target: target, Scope: scope || "Instance", ...selected,
        ahb: selected.rec ? completeQuote(selected.rec, "Ahb") : null,
        Status: selected.rec?.Status || matches[0]?.Status || "Unavailable" });
    });
  });
  const showAhb = configuration.SqlHybridBenefit === true || configuration.WindowsHybridBenefit === true ||
    configuration.AhbEligible === true || configuration.AzureHybridBenefit === true ||
    sizingRows.some(row => row.ahb);
  function planTotal(target, scenario) {
    const rows = sizingRows.filter(row => row.Target === target);
    return rows.length && rows.every(row => row[scenario]) ?
      rows.reduce((sum, row) => sum + row[scenario].TotalMonthly, 0) : null;
  }
  const costText = amount => isAmount(amount) ? money(amount, configuration.Currency) : "Unavailable";
  function compareCost(left, right) {
    if (!isAmount(left)) return isAmount(right) ? 1 : 0;
    if (!isAmount(right)) return -1;
    return left - right;
  }
  const compatibilityOrder = { Ready: 0, Compatible: 0, ReadyWithWarnings: 1, Unknown: 2, NeedsReview: 2, NotReady: 3, Blocked: 3 };
  function compareTargets(left, right) {
    return value(compatibilityOrder, left.Compatibility, 4) - value(compatibilityOrder, right.Compatibility, 4) ||
      compareCost(left.MonthlyPayg, right.MonthlyPayg) || targets.indexOf(left.Target) - targets.indexOf(right.Target);
  }
  const generated = new Date(typeof data.GeneratedAt === "string" ? data.GeneratedAt : NaN);
  byId("snapshot-meta").textContent = text(value(data.Source, "Instance")) + " · " +
    (Number.isFinite(generated.getTime()) ? generated.toISOString().slice(0, 16).replace("T", " ") + " UTC" : "Generation time unavailable");
  const versions = { 11: "2012", 12: "2014", 13: "2016", 14: "2017", 15: "2019", 16: "2022", 17: "2025" };
  byId("migration-context").textContent = [
    own(versions, value(data.Source, "VersionMajor")) ? "SQL Server " + versions[data.Source.VersionMajor] : "SQL Server version unavailable",
    value(data.Source, "Edition"), databases.length ? plural(databases.length, "database") : "Inventory unavailable"
  ].filter(Boolean).join(" · ");
  const targetRows = targets.map(target => {
    const summary = array(data.Targets).find(row => row.Target === target) || {};
    const counts = [
      [value(summary, "BlockerCount"), "blocker"], [value(summary, "WarningCount"), "warning"],
      [value(summary, "ReviewCount"), "check"]
    ].filter(([count]) => isAmount(count) && count > 0)
      .map(([count, label]) => plural(count, label) + (label === "check" ? " to review" : ""));
    return { Target: target, Compatibility: value(summary, "Compatibility", "Not assessed"),
      Work: counts.join(" · ") || (own(summary, "BlockerCount") ? "No findings recorded" : "Not assessed"),
      Sizing: summary.SizingStatus === "Skipped" ? "Not requested" : value(summary, "SizingStatus", "Unavailable"),
      MonthlyPayg: summary.SizingStatus === "Skipped" ? null : planTotal(target, "payg"),
      Payg: summary.SizingStatus === "Skipped" ? "Not requested" : costText(planTotal(target, "payg")),
      Ahb: summary.SizingStatus === "Skipped" ? "Not requested" : costText(planTotal(target, "ahb")) };
  }).sort(compareTargets);
  table(byId("target-cards"), targetRows, [
    { label: "Target", render: row => element("strong", targetNames[row.Target]) },
    { label: "Readiness", render: row => badge(row.Compatibility) },
    { key: "Work", label: "Migration work" }, { key: "Sizing", label: "Sizing" },
    { key: "Payg", label: "PAYG / month" },
    ...(showAhb ? [{ key: "Ahb", label: "AHB / month" }] : [])
  ], "Migration readiness and total cost of the configurations shown below");
  byId("migration-capture").textContent = performance.State === "Skipped" ?
    "Sizing was not requested. Pricing was not requested." :
    (performance.PerformanceSource === "SqlDmv" ? "SQL DMV observation: " : "Performance observation: ") +
    duration(performance.UsableSeconds) + " usable" +
    (isAmount(performance.RequestedSeconds) ? " / " + duration(performance.RequestedSeconds) + " requested" : "") +
    " · Capture: " + text(performance.State) + " · " + plural(array(performance.Gaps).length, "reported gap") +
    ". Confirm that this window represents normal and peak workload.";

  function groupedFindings(category) {
    const groups = new Map();
    findings.filter(row => row.Category === category).forEach(row => {
      const key = JSON.stringify([row.Target, row.RuleId, row.Remediation]);
      if (!groups.has(key)) groups.set(key, { ...row, Rows: [] });
      groups.get(key).Rows.push(row);
    });
    return Array.from(groups.values());
  }
  const actions = groupedFindings("Issue"), warnings = groupedFindings("Warning");
  function actionTable(parent, rows, caption) {
    table(parent, rows, [
      { label: "Target", render: row => element("span", targetNames[row.Target] || row.Target) },
      { label: "Finding", render: row => element("strong", humanize(row.RuleId)) },
      { label: "Affected", render: row => {
        const scopes = Array.from(new Set(row.Rows.map(item => item.Database || "Instance")));
        const details = element("details");
        details.append(element("summary", scopes.join(", ") + " · " + plural(row.Rows.length, "occurrence")));
        const list = element("ul", null, "affected-list");
        row.Rows.forEach(item => list.append(element("li", [item.Database || "Instance", item.Object,
          isAmount(item.Line) ? "line " + item.Line : null, item.Message].filter(Boolean).join(" · "))));
        details.append(list);
        return details;
      }},
      { label: "Required action", render: row => {
        const cell = element("div");
        cell.append(element("p", row.Remediation || row.Message || "Review the complete finding."));
        if (row.SourceUrl) cell.append(documentation(row.SourceUrl));
        return cell;
      }}
    ], caption);
  }
  if (actions.length) actionTable(byId("migration-actions"), actions, "Migration blockers grouped by target and rule");
  else empty(byId("migration-actions"), evaluations.length ? "No migration blockers recorded. Review outstanding evidence and warnings before choosing a target." :
    "Compatibility evidence is unavailable. Migration readiness has not been established.");
  const reviewTargets = targets.filter(target => evaluations.some(row => row.Target === target && ["NeedsReview", "Error"].includes(row.Status)) ||
    array(data.Targets).some(row => row.Target === target && row.ReviewCount > 0));
  const incompleteCoverage = targets.filter(target => {
    const rows = evaluations.filter(row => row.Target === target);
    const expected = target === "SqlDatabase" ? 30 : target === "ManagedInstance" ? 34 : 1;
    return new Set(rows.map(row => row.RuleId).filter(Boolean)).size < expected;
  });
  if (reviewTargets.length || incompleteCoverage.length) {
    const note = element("p", [
      reviewTargets.length ? "Manual review remains for " + reviewTargets.map(target => targetNames[target]).join(", ") + "." : "",
      incompleteCoverage.length ? "Incomplete rule coverage: " + incompleteCoverage.map(target => targetNames[target]).join(", ") + "." : ""
    ].filter(Boolean).join(" ") + " ", "review-note");
    const link = element("a", "Review unverified checks and evidence limits");
    link.href = "#coverage";
    note.append(link);
    byId("migration-reviews").append(note);
  }
  byId("migration-warnings").querySelector("summary").textContent = "Warnings and migration planning (" + warnings.length + " grouped findings)";
  if (warnings.length) actionTable(byId("migration-warning-table"), warnings, "Advisory findings grouped by target and rule");
  else empty(byId("migration-warning-table"), "No advisory findings supplied.");

  const configurationLabel = rec => rec.Target === "SqlVm" ? text(rec.VmSize) +
    (rec.VmPreview ? " (preview)" : "") : [humanize(rec.ServiceTier), rec.Hardware].filter(Boolean).join(" · ");
  const storageLabel = rec => {
    if (rec.Target !== "SqlVm") return isAmount(rec.ReservedStorageGB) ? number(rec.ReservedStorageGB) + " GiB reserved" :
      number(rec.DataGB) + " GiB data / " + number(rec.LogGB) + " GiB log";
    return humanize(rec.DiskType) + " · " + number(rec.DataGB) + " GiB data / " + number(rec.LogGB) + " GiB log\n" +
      "tempdb: " + (rec.TempdbPlacement === "LocalTemporary" ? "local temporary storage" : humanize(rec.TempdbPlacement));
  };
  if (recommendations.length) {
    const databaseRows = sizingRows.filter(row => row.Target === "SqlDatabase")
      .sort((left, right) => compareCost(left.payg?.TotalMonthly, right.payg?.TotalMonthly) ||
        left.Scope.localeCompare(right.Scope, undefined, { numeric: true, sensitivity: "base" }))
      .map(row => ({ ...row, Payg: costText(row.payg?.TotalMonthly), Ahb: costText(row.ahb?.TotalMonthly) }));
    const sizingTargets = targetRows.map(summary => ({
      ...(summary.Target === "SqlDatabase" ? {} : sizingRows.find(row => row.Target === summary.Target)), ...summary,
      Aggregate: summary.Target === "SqlDatabase"
    }));
    const sizedColumns = [
      { label: "Sized option", render: row => element("span", row.Aggregate ?
        (databaseRows.length ? plural(databaseRows.length, "database") + " · individual SKUs" : "Database inventory unavailable") :
        row.rec ? configurationLabel(row.rec) : row.Status) },
      { label: "CPU / memory", render: row => element("span", row.Aggregate ? "Per database" :
        row.rec ? number(row.rec.VCores) + " vCores / " + number(row.rec.MemoryGB) + " GiB" : "Unavailable") },
      { label: "Storage", render: row => element("span", row.Aggregate ? "Per database" : row.rec ? storageLabel(row.rec) +
        (row.Target === "SqlVm" && row.payg?.IsSuggested === false ? "\nLatency preference: review" : "") : "Unavailable") },
      { key: "Payg", label: "PAYG / month" },
      ...(showAhb ? [{ key: "Ahb", label: "AHB / month" }] : [])
    ];
    const sizingColumns = [{ label: "Target", render: row => {
      const cell = element("div");
      cell.append(element("strong", targetNames[row.Target]), element("br"), badge(row.Compatibility));
      return cell;
    }}, ...sizedColumns];
    const sizingTable = table(byId("migration-sizing-table"), sizingTargets, sizingColumns,
      "Sizing by migration readiness, then total monthly PAYG cost");
    if (databaseRows.length) {
      const databaseDetails = element("details");
      databaseDetails.id = "sql-database-sizing";
      databaseDetails.append(element("summary", "Per-database sizing and cost (" + plural(databaseRows.length, "database") + ")"));
      table(databaseDetails, databaseRows, [{ key: "Scope", label: "Database" }, ...sizedColumns],
        "Individual Azure SQL Database sizing recommendations and monthly costs");
      const detailRow = element("tr", null, "database-sizing-details");
      const detailCell = element("td");
      detailCell.colSpan = sizingColumns.length;
      detailCell.append(databaseDetails);
      detailRow.append(detailCell);
      sizingTable.querySelector('tr[data-target="SqlDatabase"]').after(detailRow);
    }
  } else empty(byId("migration-sizing-table"), "No sizing recommendation available. A performance capture is required for sizing and cost estimates.");
  byId("migration-price-basis").textContent = text(configuration.Region) + " · " + text(configuration.Currency) +
    " · " + text(configuration.HoursPerMonth) + " hours/month. Totals match shown options; missing complete quotes make the total unavailable." +
    (showAhb ? " AHB prices use these same configurations and require license eligibility." : " Azure Hybrid Benefit was not asserted.") +
    " Compatibility is separate from cost. Review availability, backup, networking, and other exclusions.";
  facts(byId("source-summary"), ["Instance", "ComputerName", "VersionMajor", "Edition"].map(key => [key, value(data.Source, key)]));
  if (databases.length) {
    const inventoryFields = ["Id", "Database", "Name", "State", "AssessmentState", "CompatibilityLevel", "DataMB", "LogMB", "SizeGB", "DataGB", "LogGB"];
    table(byId("inventory-content"), databases, columns(inventoryFields.filter(key => databases.some(row => own(row, key)))), "Database inventory (MB and GB are labeled as supplied)");
    detail(byId("inventory-content"), "Inventory evidence and access/exclusion details", databases);
  } else empty(byId("inventory-content"), "Database inventory was not included in this assessment. No inventory access or completeness is assumed.");
  detail(byId("inventory-content"), "Dependencies", value(data, "Dependencies", value(inventory, "Dependencies")));
  detail(byId("inventory-content"), "Additional inventory evidence", !Array.isArray(inventory) ? inventory : null);

  const clientEvidence = value(data, "ClientDependencies", {}) || {};
  const clients = array(clientEvidence.Clients);
  facts(byId("client-summary"), [
    ["Snapshot status", value(clientEvidence, "Status", "NotCollected")],
    ["Successful snapshots", value(clientEvidence, "SnapshotsObserved", 0)],
    ["Unavailable / legacy snapshots", text(value(clientEvidence, "SnapshotsUnavailable", 0)) + " / " + text(value(clientEvidence, "SnapshotsNotCollected", 0))],
    ["First / last successful snapshot (UTC)", text(clientEvidence.FirstSnapshotAt) + " / " + text(clientEvidence.LastSnapshotAt)],
    ["Capture cadence (seconds)", clientEvidence.SampleIntervalSeconds]
  ]);
  if (!value(clientEvidence, "SnapshotsObserved", 0)) {
    empty(byId("client-summary"), "No usable client snapshots. This does not establish that no external machines connect to SQL Server.");
  }
  const clientFilter = element("label", "Client location");
  const clientLocation = element("select");
  clientLocation.id = "client-filter-location";
  clientFilter.htmlFor = clientLocation.id;
  [["", "All locations"], ["Remote", "Remote"], ["Local", "Local"], ["Unknown", "Unknown"]].forEach(([key, title]) => {
    const option = element("option", title); option.value = key; clientLocation.append(option);
  });
  clientFilter.append(clientLocation);
  const clientSearchLabel = element("label", "Search clients");
  const clientSearch = element("input");
  clientSearch.id = "client-filter-text"; clientSearch.type = "search";
  clientSearchLabel.htmlFor = clientSearch.id; clientSearchLabel.append(clientSearch);
  byId("client-filters").append(clientFilter, clientSearchLabel);
  function drawClients() {
    const query = clientSearch.value.trim().toLocaleLowerCase();
    const rows = clients.filter(row => (!clientLocation.value || row.Location === clientLocation.value) &&
      (!query || JSON.stringify(row).toLocaleLowerCase().includes(query)));
    byId("client-count").textContent = rows.length + " of " + clients.length + " observed client groups shown";
    byId("client-table").replaceChildren();
    table(byId("client-table"), rows, [
      ...columns(["Location", "ClientAddress", "HostName", "ProgramName", "LoginName"]),
      { key: "Databases", label: "Observed database contexts", render: row => element("span", array(row.Databases).join(", ") || "Not available") },
      ...columns(["SamplesSeen", "PeakSessions", "FirstObservedAt", "LastObservedAt"])
    ], "Observed inbound clients (sightings, not login counts; UTC times)", true);
  }
  clientLocation.addEventListener("change", drawClients);
  clientSearch.addEventListener("input", drawClients);
  drawClients();
  detail(byId("client-details"), "Driver, transport, authentication, and encryption evidence", clients);
  detail(byId("client-details"), "Client collection diagnostics", clientEvidence.Diagnostics);
  detail(byId("client-details"), "Observation method and limitations", clientEvidence.Notes);

  const evaluationIndex = new Map();
  const evaluationKey = row => JSON.stringify([row.Target, row.RuleId, row.Database || ""]);
  evaluations.forEach(row => {
    const key = evaluationKey(row);
    if (!evaluationIndex.has(key)) evaluationIndex.set(key, []);
    evaluationIndex.get(key).push(row.Status);
  });
  const findingStatus = row => {
    const states = evaluationIndex.get(evaluationKey(row)) || [];
    return ["Error", "NeedsReview", "Finding", "Pass", "NotApplicable"].find(state => states.includes(state)) || "Finding";
  };
  const findingControls = filteredTable("findings", findings,
    [...columns(["Target", "RuleId", "Category", "PublishedCategory", "Scope", "Database", "Object", "Line", "Message", "Remediation"]),
      { label: "Evaluation status", render: row => element("span", findingStatus(row)) }, docColumn], findingStatus);
  const coverage = byId("coverage-summary");
  targets.forEach(target => {
    const rows = evaluations.filter(row => row.Target === target);
    const uniqueRules = new Set(rows.map(row => row.RuleId).filter(Boolean)).size;
    const expected = target === "SqlDatabase" ? 30 : target === "ManagedInstance" ? 34 : null;
    const description = targetNames[target] + ": " + uniqueRules + (expected ? " / " + expected : "") + " distinct rule mappings supplied; " +
      ["Pass", "Finding", "NotApplicable", "NeedsReview", "Error"].map(status => status + " " + rows.filter(row => row.Status === status).length).join(" · ");
    coverage.append(element("p", description));
    if (!rows.length || (expected && uniqueRules < expected)) coverage.append(element("p", "Incomplete or absent rule coverage for " + targetNames[target] + ". Do not infer unlisted outcomes.", "notice"));
  });
  const coverageControls = filteredTable("coverage", evaluations, [...columns(["Target", "RuleId", "Database", "Status", "Category", "Message"]), docColumn], row => row.Status);

  const state = value(performance, "State", "Unavailable");
  byId("capture-summary").append(badge(state));
  if (state !== "Completed") byId("capture-summary").append(element("p", "Provisional or unavailable evidence: performance-dependent sizing and prices must be reviewed.", "notice"));
  facts(byId("capture-summary"), [
    ["Performance source", performance.PerformanceSource],
    ["Requested observation (seconds)", performance.RequestedSeconds],
    ["Usable observation (seconds)", performance.UsableSeconds],
    ["Actual collection span (seconds)", performance.WallSeconds],
    ["Coverage (usable / requested)", typeof performance.UsableSeconds === "number" && performance.RequestedSeconds > 0 ?
      (100 * performance.UsableSeconds / performance.RequestedSeconds).toFixed(1) + "% (observation time only)" : "Not available"]
  ]);
  const gaps = array(performance.Gaps);
  if (gaps.length) {
    table(byId("capture-gaps"), gaps.map(gap => typeof gap === "object" ? gap : { Reason: gap }),
      columns(["Start", "End", "StartTime", "EndTime", "DurationSeconds", "Reason"]), "Capture gaps and interruptions");
    detail(byId("capture-gaps"), "Complete gap evidence", gaps);
  } else empty(byId("capture-gaps"), "No explicit gaps supplied; this does not establish uninterrupted observation.");
  detail(byId("capture-gaps"), "Missing metrics", performance.MissingMetrics);
  detail(byId("capture-summary"), "Report series downsampling and original point counts", performance.ReportSeries);
  table(byId("metric-summary"), array(performance.Summary), columns(["Metric", "Database", "P95", "Peak", "Unit"]), "Percentiles and peaks from supplied evidence");
  detail(byId("metric-summary"), "Capture evidence and assumptions", Object.fromEntries(Object.entries(performance).filter(([key]) => !["Series", "Summary", "Gaps"].includes(key))));

  // Downsample only for drawing. Keep global extrema and split gaps before selecting points.
  function downsample(points, limit) {
    if (points.length <= limit) return points;
    const selected = [points[0]];
    const buckets = Math.max(1, Math.floor((limit - 2) / 2));
    const width = (points.length - 2) / buckets;
    for (let bucket = 0; bucket < buckets; bucket++) {
      const slice = points.slice(1 + Math.floor(bucket * width), 1 + Math.floor((bucket + 1) * width));
      if (!slice.length) continue;
      let low = slice[0], high = slice[0];
      slice.forEach(point => { if (point.y < low.y) low = point; if (point.y > high.y) high = point; });
      [low, high].sort((a, b) => a.x - b.x).forEach(point => { if (selected[selected.length - 1] !== point) selected.push(point); });
    }
    selected.push(points[points.length - 1]);
    return selected;
  }
  function chart(metric, title, unit) {
    const figure = element("figure");
    const caption = element("figcaption", title + " (" + unit + ")");
    figure.append(caption);
    const series = array(performance.Series).map(row => ({ x: Date.parse(row.Timestamp), y: value(row, metric) }))
      .filter(point => Number.isFinite(point.x)).sort((a, b) => a.x - b.x);
    const valid = series.filter(point => typeof point.y === "number" && Number.isFinite(point.y));
    if (!valid.length) { empty(figure, "Metric unavailable. Missing samples are not zero."); byId("performance-charts").append(figure); return; }
    const intervals = series.slice(1).map((point, index) => point.x - series[index].x).filter(delta => delta > 0).sort((a, b) => a - b);
    const cadence = intervals.length ? intervals[Math.floor((intervals.length - 1) / 2)] : Infinity;
    const sampleSeconds = value(performance, "SampleIntervalSeconds");
    const gapThreshold = performance.ReportSeries ? Infinity :
      typeof sampleSeconds === "number" && sampleSeconds > 0 ? sampleSeconds * 1500 : cadence * 1.5;
    const explicitGaps = [...gaps, ...array(value(performance.ReportSeries, "Discontinuities"))]
      .map(gap => [Date.parse(gap.Start || gap.StartTime || gap.StartedAt), Date.parse(gap.End || gap.EndTime || gap.EndedAt)])
      .filter(([start, end]) => Number.isFinite(start) && Number.isFinite(end));
    let segments = [], current = [];
    series.forEach(point => {
      const previous = current[current.length - 1];
      if (typeof point.y !== "number" || !Number.isFinite(point.y)) {
        if (current.length) segments.push(current);
        current = [];
        return;
      }
      if (previous && (point.x - previous.x > gapThreshold ||
        explicitGaps.some(([start, end]) => previous.x < end && point.x > start))) {
        segments.push(current);
        current = [];
      }
      current.push(point);
    });
    if (current.length) segments.push(current);
    let minimum = valid[0].y, maximum = valid[0].y;
    valid.forEach(point => { minimum = Math.min(minimum, point.y); maximum = Math.max(maximum, point.y); });
    const first = valid[0].x, last = valid[valid.length - 1].x;
    const x = timestamp => 56 + (timestamp - first) / (last - first || 1) * 520;
    const y = amount => 170 - (amount - minimum) / (maximum - minimum || 1) * 140;
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("viewBox", "0 0 620 216");
    svg.setAttribute("role", "img");
    svg.setAttribute("aria-label", title + ": minimum " + minimum + ", peak " + maximum + " " + unit + "; " + valid.length + " usable points; gaps are disconnected.");
    function shape(tag, attributes, content) {
      const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
      Object.entries(attributes).forEach(([key, val]) => node.setAttribute(key, String(val)));
      if (content != null) node.textContent = content;
      svg.append(node);
    }
    shape("line", { x1: 56, y1: 170, x2: 576, y2: 170, class: "chart-axis" });
    shape("line", { x1: 56, y1: 30, x2: 56, y2: 170, class: "chart-axis" });
    shape("text", { x: 4, y: 32, class: "chart-label" }, maximum.toLocaleString(undefined, { maximumFractionDigits: 2 }));
    shape("text", { x: 4, y: 174, class: "chart-label" }, minimum.toLocaleString(undefined, { maximumFractionDigits: 2 }));
    shape("text", { x: 56, y: 198, class: "chart-label" }, new Date(first).toISOString());
    shape("text", { x: 576, y: 212, class: "chart-label", "text-anchor": "end" }, new Date(last).toISOString());
    segments.forEach(segment => {
      const points = downsample(segment, Math.max(4, Math.floor(400 * segment.length / valid.length)));
      if (points.length === 1) shape("circle", { cx: x(points[0].x), cy: y(points[0].y), r: 3, class: "chart-point" });
      else shape("polyline", { points: points.map(point => x(point.x) + "," + y(point.y)).join(" "), class: "chart-line" });
    });
    figure.append(svg, element("p", valid.length + " usable points · " + segments.length + " connected segment(s) · peak " + maximum + " " + unit, "muted"));
    byId("performance-charts").append(figure);
  }
  [["CpuPercent", "CPU", "%"], ["MemoryGB", "SQL memory", "GB"], ["Iops", "I/O operations", "IOPS"],
    ["ThroughputMBps", "I/O throughput", "MB/s"], ["LogMBps", "Log generation", "MB/s"]].forEach(metric => chart(...metric));

  if (!recommendations.length) empty(byId("recommendation-content"), "No sizing recommendation supplied. Missing evidence is not a zero-sized workload.");
  recommendations.forEach(row => {
    const card = element("details", null, "detail-card");
    const summary = element("summary", (targetNames[row.Target] || text(row.Target)) + " / " +
      text(row.Database || "Instance") + " / " + configurationLabel(row) + (row.DiskType ? " / " + humanize(row.DiskType) : "") + " ");
    summary.append(badge(row.Status));
    card.append(summary);
    facts(card, ["RecommendationId", "CatalogId", "DiskType", "ServiceTier", "Hardware", "VCores", "MemoryGB", "AdditionalMemoryGB", "DataGB", "LogGB", "TempdbGB", "ReservedStorageGB", "ProvisionedIops", "IncludedIops", "AdditionalIops", "TempdbPlacement", "VmSize", "BaseVmSize", "BaseVCores", "VmGeneration", "VmPreview", "LocalTempDisks", "LocalTempDiskGB", "LocalTempGB", "LocalTempDiskType", "RemoteDiskController", "SqlEdition", "SqlMajorVersion", "Confidence", "Reason"].map(key => [key, value(row, key)]));
    detail(card, "Provisioned disks (per-disk GiB, IOPS and decimal MB/s; Count is quantity)", row.DiskLayout);
    detail(card, "Observed SQL latency and volume queue evidence (not a target SLA)", row.StorageAssessment);
    detail(card, "Constraints, resource limits, and no-fit evidence", row.Constraints);
    detail(card, "Sizing evidence, headroom, and alternatives", Object.fromEntries(Object.entries(row).filter(([key]) =>
      !["RecommendationId", "Target", "Database", "Status", "Constraints", "PriceComponents"].includes(key))));
    detail(card, "Required price components", row.PriceComponents);
    byId("recommendation-content").append(card);
  });
  detail(byId("recommendation-content"), "Assessment sizing evidence", data.SizingEvidence);
  facts(byId("price-assumptions"), [
    ["Region", value(data.Configuration, "Region")], ["Currency", value(data.Configuration, "Currency")],
    ["Monthly hours", value(data.Configuration, "HoursPerMonth")],
    ["AHB eligibility assertion", value(data.Configuration, "AhbEligible", value(data.Configuration, "AzureHybridBenefit", "Not supplied; review eligibility"))]
  ]);
  detail(byId("price-assumptions"), "All configured pricing and model assumptions", data.Configuration);
  if (!prices.length) empty(byId("pricing-content"), "No price quotes supplied. This does not mean the workload costs zero.");
  const diskComparison = recommendations.filter(row => row.Target === "SqlVm" && row.DiskType).map(row => {
    const payg = prices.find(quote => quote.RecommendationId === row.RecommendationId && quote.Scenario === "Payg");
    const ahb = prices.find(quote => quote.RecommendationId === row.RecommendationId && quote.Scenario === "Ahb");
    return {
      DiskType: row.DiskType, VmSize: row.VmSize, SizingStatus: row.Status,
      PaygMonthly: payg?.Status === "Complete" ? money(payg.TotalMonthly, payg.Currency) : "Unavailable",
      AhbMonthly: ahb?.Status === "Complete" ? money(ahb.TotalMonthly, ahb.Currency) : "Unavailable",
      SuggestedPayg: !!payg?.IsSuggested, SuggestedAhb: !!ahb?.IsSuggested,
      Suggestion: payg?.SuggestionReason || row.Reason
    };
  });
  if (diskComparison.length) {
    table(byId("pricing-content"), diskComparison, columns(["DiskType", "VmSize", "SizingStatus", "PaygMonthly", "AhbMonthly", "SuggestedPayg", "SuggestedAhb", "Suggestion"]), "VM disk alternatives: total VM, licensing and storage costs");
    byId("pricing-content").append(element("p", "Suggestions compare complete quotes within the observed latency policy, not negotiated prices or guaranteed target latency. A high queue alone does not establish a bottleneck. Ultra capacity billing is conservatively rounded because published billing references conflict.", "notice"));
  }
  prices.forEach(quote => {
    const card = element("details", null, "detail-card");
    const rec = recommendations.find(row => row.RecommendationId === quote.RecommendationId);
    const summary = element("summary", (rec ? targetNames[rec.Target] + " / " + text(rec.Database || "Instance") +
      " / " + configurationLabel(rec) + (rec.DiskType ? " / " + humanize(rec.DiskType) : "") : "Unmatched recommendation") +
      " / " + text(quote.Scenario) + " ");
    summary.append(badge(quote.Status));
    if (quote.Status === "Complete") summary.append(element("span", money(quote.TotalMonthly, quote.Currency)));
    card.append(summary);
    facts(card, [
      ["Total monthly (" + text(quote.Status) + ")", money(quote.TotalMonthly, quote.Currency)],
      ["Region / monthly hours", text(quote.Region) + " / " + text(quote.HoursPerMonth)]
    ]);
    if (quote.DiskType) facts(card, [["Disk type", quote.DiskType], ["Suggested for this scenario", quote.IsSuggested], ["Suggestion", quote.SuggestionReason], ["Disk billing policy", quote.DiskBillingPolicy]]);
    if (quote.Status !== "Complete") card.append(element("p", "Not a complete estimate. Inspect missing components, eligibility, and errors before using this total.", "notice"));
    table(card, array(quote.Components), columns(["Component", "MeterId", "Quantity", "Unit", "Rate", "TierMinimumUnits", "MonthlyCost", "EffectiveStartDate", "RetrievedAt"]), "Itemized " + text(quote.Scenario) + " price components");
    detail(card, "Price errors and missing meters", quote.Errors);
    detail(card, "Price freshness, allowances, exclusions, and quote evidence", Object.fromEntries(Object.entries(quote).filter(([key]) => !["Components", "Errors"].includes(key))));
    byId("pricing-content").append(card);
  });
  facts(byId("provenance-content"), [["Assessment ID", data.AssessmentId], ["Schema version", data.SchemaVersion], ["Generated at", data.GeneratedAt]]);
  [["Versions and collection identity", data.Provenance], ["Configuration", data.Configuration], ["Assumptions", data.Assumptions],
    ["Known limitations", data.Limitations], ["Diagnostics", data.Diagnostics]].forEach(([title, content]) => detail(byId("provenance-content"), title, content));
  const references = array(data.DocumentationReferences);
  references.forEach(reference => {
    const p = element("p");
    p.append(documentation(typeof reference === "string" ? reference : reference.SourceUrl));
    byId("provenance-content").append(p);
  });
  byId("provenance-content").append(element("p", "This report contains infrastructure and client identifiers. Review before sharing. SQL definitions and job-step commands are stored only in the separate collection bundle."));
  byId("provenance-content").append(element("p", "Compatibility, sizing, and price completeness are assessed separately. Lower cost does not determine the preferred target. Application-only SQL and unavailable evidence require separate review. Reload the page after regenerating the report."));
  document.addEventListener("click", event => {
    const link = event.target.closest("a[href^='#']");
    if (!link) return;
    let node = byId(link.getAttribute("href").slice(1));
    while (node) {
      if (node.tagName === "DETAILS") node.open = true;
      node = node.parentElement;
    }
  });
  const print = () => {
    findingControls.reset.click();
    coverageControls.reset.click();
    clientLocation.value = ""; clientSearch.value = ""; drawClients();
  };
  window.addEventListener("beforeprint", print);
  byId("print-report").addEventListener("click", () => { print(); window.print(); });
})();
