import fs from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { FileBlob, Presentation, PresentationFile } from "@oai/artifact-tool";

const [contentPath, runDir, finalPath, runtimePython, skillDir] = process.argv.slice(2);
if (!contentPath || !runDir || !finalPath || !runtimePython || !skillDir) {
  throw new Error("Usage: build-deck.mjs <content.json> <runDir> <final.pptx> <python> <presentationSkillDir>");
}

const FONT = "Microsoft YaHei";
const COLORS = {
  navy: "#123B5D",
  blue: "#1477B8",
  cyan: "#45AFCB",
  pale: "#EAF6FB",
  pale2: "#F5FAFC",
  text: "#193247",
  muted: "#60778A",
  border: "#B8D9E8",
  white: "#FFFFFF",
  amber: "#C77700",
  amberPale: "#FFF5DE",
  red: "#B43B3B",
  redPale: "#FFF0F0",
};
const W = 1280;
const H = 720;
const EMU = "12192000,6858000";
const buildDir = path.join(runDir, ".build");
const previewDir = path.join(runDir, "deliverables", "slides");
const content = JSON.parse(await fs.readFile(contentPath, "utf8"));

await fs.mkdir(buildDir, { recursive: true });
await fs.mkdir(previewDir, { recursive: true });
await fs.mkdir(path.dirname(finalPath), { recursive: true });

const presentation = Presentation.create({ slideSize: { width: W, height: H } });
presentation.theme.defaultFont = FONT;

function addText(slide, text, pos, style = {}, options = {}) {
  const shape = slide.shapes.add({
    geometry: options.geometry ?? "textbox",
    name: options.name,
    position: { left: pos.x, top: pos.y, width: pos.w, height: pos.h },
    fill: options.fill ?? "none",
    line: options.line ?? { style: "solid", fill: "none", width: 0 },
  });
  shape.text = text;
  shape.text.style = {
    typeface: FONT,
    fontSize: style.fontSize ?? "20pt",
    color: style.color ?? COLORS.text,
    bold: style.bold ?? false,
    verticalAlignment: style.verticalAlignment ?? "middle",
    textAlign: style.textAlign ?? "left",
    autoFit: style.autoFit ?? "shrinkText",
  };
  return shape;
}

function addTitle(slide, title, page) {
  addText(slide, title, { x: 72, y: 36, w: 1040, h: 62 }, {
    fontSize: "30pt", bold: true, color: COLORS.navy, autoFit: "none",
  }, { name: `slide-${page}-title` });
  addText(slide, String(page).padStart(2, "0"), { x: 1138, y: 42, w: 70, h: 44 }, {
    fontSize: "16pt", bold: true, color: COLORS.blue, textAlign: "right",
  }, { name: `slide-${page}-number` });
}

function addFooter(slide, text = "医学内容需人工确认后使用") {
  addText(slide, text, { x: 72, y: 675, w: 1136, h: 24 }, {
    fontSize: "10pt", color: COLORS.muted, verticalAlignment: "middle",
  });
}

async function imageBytes(imagePath) {
  const bytes = await fs.readFile(imagePath);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
}

async function addImage(slide, imagePath, pos, alt) {
  slide.images.add({
    blob: await imageBytes(imagePath),
    contentType: "image/png",
    alt,
    fit: "contain",
    position: { left: pos.x, top: pos.y, width: pos.w, height: pos.h },
  });
}

function styleTable(table, { header = true, warning = false, fontSize = "14pt", firstColumnBold = false } = {}) {
  table.borders.assign({ style: "solid", fill: COLORS.border, width: 1 });
  for (let r = 0; r < table.rows.length; r += 1) {
    for (let c = 0; c < table.columns.length; c += 1) {
      const cell = table.getCell(r, c);
      cell.fill = header && r === 0 ? COLORS.navy : (warning && r % 2 === 1 ? COLORS.amberPale : (r % 2 === 1 ? COLORS.pale2 : COLORS.white));
      cell.text.style = {
        typeface: FONT,
        fontSize,
        color: header && r === 0 ? COLORS.white : COLORS.text,
        bold: (header && r === 0) || (firstColumnBold && c === 0),
        autoFit: "shrinkText",
        verticalAlignment: "middle",
      };
    }
  }
}

function setNotes(slide, pages, extra = "") {
  slide.speakerNotes.text = `Source: ${content.source.file}, source pages ${pages.join(", ")}. ${extra}`.trim();
}

// 1 Cover
{
  const spec = content.slides[0];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.pale2;
  addText(slide, "护理教学 · 原创重组 MVP", { x: 80, y: 76, w: 520, h: 38 }, {
    fontSize: "14pt", bold: true, color: COLORS.blue,
  });
  addText(slide, spec.title, { x: 80, y: 152, w: 690, h: 150 }, {
    fontSize: "44pt", bold: true, color: COLORS.navy, verticalAlignment: "top", autoFit: "shrinkText",
  });
  addText(slide, spec.content.subtitle, { x: 84, y: 322, w: 540, h: 60 }, {
    fontSize: "22pt", color: COLORS.muted,
  });
  addText(slide, "识别  /  评估  /  处理", { x: 84, y: 404, w: 540, h: 48 }, {
    fontSize: "18pt", bold: true, color: COLORS.blue,
  });
  await addImage(slide, path.join(runDir, "source-media", "image11.png"), { x: 795, y: 94, w: 350, h: 470 }, "原稿中的静脉与输液示意图");
  addText(slide, spec.content.footer, { x: 84, y: 622, w: 740, h: 34 }, {
    fontSize: "11pt", color: COLORS.muted,
  });
  setNotes(slide, spec.source_pages, "The image is extracted from the source PPTX and reused once.");
}

// 2 Case
{
  const spec = content.slides[1];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.white;
  addTitle(slide, spec.title, 2);
  addText(slide, spec.content.case_text, { x: 76, y: 132, w: 600, h: 96 }, {
    fontSize: "25pt", bold: true, color: COLORS.text, verticalAlignment: "top",
  });
  addText(slide, "思考问题", { x: 76, y: 254, w: 220, h: 40 }, {
    fontSize: "17pt", bold: true, color: COLORS.blue,
  });
  spec.content.questions.forEach((q, i) => {
    addText(slide, `${i + 1}. ${q}`, { x: 84, y: 306 + i * 72, w: 590, h: 54 }, {
      fontSize: "18pt", color: COLORS.text,
    });
  });
  addText(slide, spec.content.caveat, { x: 76, y: 548, w: 610, h: 66 }, {
    fontSize: "13pt", color: COLORS.amber, bold: true,
  }, { fill: COLORS.amberPale, line: { style: "solid", fill: "#E9C98A", width: 1 } });
  await addImage(slide, path.join(runDir, "source-media", "image1.png"), { x: 738, y: 128, w: 450, h: 495 }, "原稿中的输液患者插图");
  addFooter(slide);
  setNotes(slide, spec.source_pages, "The case is a concise reorganization of source slide signs and actions; no new clinical measurements were added.");
}

// 3 Learning path
{
  const spec = content.slides[2];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.pale2;
  addTitle(slide, spec.title, 3);
  spec.content.sections.forEach((section, i) => {
    const y = 150 + i * 156;
    addText(slide, section.index, { x: 86, y, w: 110, h: 92 }, {
      fontSize: "38pt", bold: true, color: i === 0 ? COLORS.blue : (i === 1 ? COLORS.cyan : COLORS.navy), textAlign: "center",
    });
    addText(slide, section.title, { x: 235, y: y + 2, w: 230, h: 50 }, {
      fontSize: "25pt", bold: true, color: COLORS.navy,
    });
    addText(slide, section.description, { x: 485, y: y + 4, w: 650, h: 50 }, {
      fontSize: "20pt", color: COLORS.text,
    });
  });
  addText(slide, "课程顺序由原稿内容重新组织", { x: 84, y: 626, w: 480, h: 30 }, {
    fontSize: "12pt", color: COLORS.muted,
  });
  addFooter(slide);
  setNotes(slide, spec.source_pages, "The original sequence was not copied. Content was regrouped into recognition, assessment, and response.");
}

// 4 Definition and signs
{
  const spec = content.slides[3];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.white;
  addTitle(slide, spec.title, 4);
  addText(slide, spec.content.definition, { x: 76, y: 130, w: 1128, h: 126 }, {
    fontSize: "21pt", color: COLORS.text, verticalAlignment: "middle",
  }, { fill: COLORS.pale, line: { style: "solid", fill: COLORS.border, width: 1 } });
  addText(slide, "局部观察的五项表现", { x: 76, y: 294, w: 520, h: 46 }, {
    fontSize: "20pt", bold: true, color: COLORS.blue,
  });
  const table = slide.tables.add({
    rows: 1,
    columns: 5,
    left: 76,
    top: 366,
    width: 1128,
    height: 112,
    columnWidths: [225, 225, 225, 225, 228],
    values: [spec.content.manifestations],
  });
  styleTable(table, { header: false, fontSize: "22pt" });
  for (let c = 0; c < 5; c += 1) {
    const cell = table.getCell(0, c);
    cell.fill = c % 2 === 0 ? COLORS.pale : COLORS.pale2;
    cell.text.style = { typeface: FONT, fontSize: "22pt", color: COLORS.navy, bold: true, textAlign: "center", verticalAlignment: "middle" };
  }
  addText(slide, "观察顺序服务于早期识别，不替代分级标准。", { x: 76, y: 522, w: 980, h: 44 }, {
    fontSize: "16pt", color: COLORS.muted,
  });
  addFooter(slide);
  setNotes(slide, spec.source_pages, "The extracted text contained OCR-like character errors; the wording was normalized against the visible source slide.");
}

// 5 Native grading table
{
  const spec = content.slides[4];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.pale2;
  addTitle(slide, spec.title, 5);
  const values = [spec.content.table_headers, ...spec.content.table_rows];
  const table = slide.tables.add({
    rows: values.length,
    columns: 3,
    left: 76,
    top: 126,
    width: 1128,
    height: 390,
    columnWidths: [130, 245, 753],
    values,
  });
  styleTable(table, { header: true, warning: true, fontSize: "13pt", firstColumnBold: true });
  addText(slide, spec.content.caveat, { x: 76, y: 546, w: 1128, h: 82 }, {
    fontSize: "13pt", color: COLORS.amber, bold: true,
  }, { fill: COLORS.amberPale, line: { style: "solid", fill: "#E9C98A", width: 1 } });
  addFooter(slide, "本页为原稿内容重排，不等同于现行标准核验");
  setNotes(slide, spec.source_pages, "The source deck does not state the edition/year of the grading standard. Human medical verification is required.");
}

// 6 Assessment dimensions
{
  const spec = content.slides[5];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.white;
  addTitle(slide, spec.title, 6);
  await addImage(slide, path.join(runDir, "source-media", "image20.png"), { x: 72, y: 144, w: 330, h: 440 }, "原稿中的护士输液观察插图");
  const rows = [
    spec.content.dimensions.map((d) => d.title),
    spec.content.dimensions.map((d) => d.items.join("\n")),
  ];
  const table = slide.tables.add({
    rows: 2,
    columns: 3,
    left: 438,
    top: 164,
    width: 750,
    height: 330,
    columnWidths: [250, 250, 250],
    values: rows,
  });
  styleTable(table, { header: true, fontSize: "16pt" });
  addText(slide, "评估覆盖输液前、穿刺时和输液维护过程。", { x: 438, y: 532, w: 750, h: 52 }, {
    fontSize: "17pt", color: COLORS.text,
  });
  addFooter(slide);
  setNotes(slide, spec.source_pages, "The image is extracted from the source PPTX and reused once.");
}

// 7 Nursing measures
{
  const spec = content.slides[6];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.pale2;
  addTitle(slide, spec.title, 7);
  const values = [["步骤", "动作", "目的或说明"], ...spec.content.steps.map((s) => [s.index, s.action, s.purpose])];
  const table = slide.tables.add({
    rows: values.length,
    columns: 3,
    left: 76,
    top: 132,
    width: 1128,
    height: 440,
    columnWidths: [120, 390, 618],
    values,
  });
  styleTable(table, { header: true, fontSize: "15pt", firstColumnBold: true });
  addText(slide, "冷热敷时机仍需完成医学核对，不能直接从原稿自动通过。", { x: 76, y: 598, w: 1128, h: 48 }, {
    fontSize: "14pt", color: COLORS.amber, bold: true,
  });
  addFooter(slide);
  setNotes(slide, spec.source_pages, "The four actions come from source slide 7. The local-care detail remains conditional on verified institutional guidance.");
}

// 8 Source conflict review
{
  const spec = content.slides[7];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.white;
  addTitle(slide, spec.title, 8);
  const values = [["来源页", "原稿表述"], ...spec.content.source_claims.map((r) => [`第${r.page}页`, r.text])];
  const table = slide.tables.add({
    rows: values.length,
    columns: 2,
    left: 76,
    top: 126,
    width: 1128,
    height: 260,
    columnWidths: [180, 948],
    values,
  });
  styleTable(table, { header: true, warning: true, fontSize: "15pt", firstColumnBold: true });
  addText(slide, "原稿未提供", { x: 76, y: 424, w: 220, h: 42 }, {
    fontSize: "18pt", bold: true, color: COLORS.red,
  });
  addText(slide, spec.content.missing_from_source.join("　/　"), { x: 250, y: 420, w: 954, h: 54 }, {
    fontSize: "17pt", color: COLORS.text,
  });
  addText(slide, spec.content.caveat, { x: 76, y: 510, w: 1128, h: 86 }, {
    fontSize: "18pt", color: COLORS.red, bold: true, textAlign: "center",
  }, { fill: COLORS.redPale, line: { style: "solid", fill: "#E5B4B4", width: 1 } });
  addFooter(slide, "冲突内容已隔离，不作为自动通过的医学结论");
  setNotes(slide, spec.source_pages, "This slide records source conflict instead of fabricating a resolution.");
}

// 9 Summary
{
  const spec = content.slides[8];
  const slide = presentation.slides.add();
  slide.background.fill = COLORS.navy;
  addText(slide, spec.title, { x: 80, y: 62, w: 1040, h: 70 }, {
    fontSize: "32pt", bold: true, color: COLORS.white,
  });
  spec.content.summary_lines.forEach((line, i) => {
    addText(slide, String(i + 1).padStart(2, "0"), { x: 92, y: 176 + i * 132, w: 95, h: 70 }, {
      fontSize: "30pt", bold: true, color: COLORS.cyan, textAlign: "center",
    });
    addText(slide, line, { x: 220, y: 168 + i * 132, w: 950, h: 92 }, {
      fontSize: "21pt", color: COLORS.white,
    });
  });
  addText(slide, spec.content.footer, { x: 84, y: 612, w: 1110, h: 48 }, {
    fontSize: "14pt", color: "#CDEAF5", bold: true,
  });
  setNotes(slide, spec.source_pages, "Summary is limited to source-supported points and retains the verification caveat.");
}

const candidatePath = path.join(buildDir, "candidate-v1.pptx");
await (await PresentationFile.exportPptx(presentation)).save(candidatePath);

const { finalizePresentation } = await import(pathToFileURL(path.join(skillDir, "container_tools", "artifact_tool_utils.mjs")).href);
const requirements = {
  explicitTotalSlideCount: 9,
  requiredNativeTableOwnerSlides: [4, 5, 6, 7, 8],
  requiredNativeChartOwnerSlides: [],
};
const finalization = await finalizePresentation({
  ...requirements,
  workspaceDir: path.dirname(runDir),
  candidatePath,
  finalPath,
  pythonExecutable: runtimePython,
  integrityValidatorPath: path.join(skillDir, "container_tools", "inspect_presentation_package_integrity.py"),
  layoutValidatorPath: path.join(skillDir, "container_tools", "inspect_presentation_layout_geometry.py"),
  layoutArgs: [
    "--expected-slide-size-emu", EMU,
    "--validate-bullet-geometry",
    "--validate-heading-fit",
    ...requirements.requiredNativeTableOwnerSlides.flatMap((number) => ["--require-native-table-slide", String(number)]),
  ],
  requiredNativeTableOwnerSlides: requirements.requiredNativeTableOwnerSlides,
  fontPolicy: { basis: "design", families: [FONT] },
  verifyArtifactToolImport: true,
  receiptPath: path.join(buildDir, `${path.basename(finalPath)}.validation.json`),
});

const verified = await PresentationFile.importPptx(await FileBlob.load(finalPath));
for (const [index, slide] of verified.slides.items.entries()) {
  const png = await verified.export({ slide, format: "png", scale: 1.25 });
  const stem = `slide-${String(index + 1).padStart(2, "0")}.png`;
  await fs.writeFile(path.join(previewDir, stem), new Uint8Array(await png.arrayBuffer()));
}
const montage = await verified.export({ format: "webp", montage: true });
await fs.writeFile(path.join(runDir, "deliverables", "deck-montage.webp"), new Uint8Array(await montage.arrayBuffer()));

console.log(JSON.stringify({
  status: "BUILT",
  finalPath,
  slides: verified.slides.items.length,
  previewDir,
  validation: finalization,
}));
