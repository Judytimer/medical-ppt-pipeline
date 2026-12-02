#!/usr/bin/env python3
"""PPTX manifest and conservative text-only flags. Not a medical checker nor visual renderer."""
import argparse, csv, hashlib, json, re, sys
from pathlib import Path
try:
 from pptx import Presentation
except ImportError:
 raise SystemExit('缺少 python-pptx。请在隔离环境安装依赖：pip install python-pptx')

CROSS = {'房地产': ['车位销售','车位开盘','充电桩新能源系统'],
         '品牌营销': ['品牌多维度渗透','超级账本','理财APP'],
         '采购生产': ['原材料到位合格率','出货正确率','完成采购成本管理体系建设']}
PLACEHOLDER = re.compile(r'(?i)\b(?:x{3,}|待填写|待补充|your name)\b')
IDENTIFIERS = re.compile(r'住院号|身份证号|姓名\s*[:：]|患者姓名')
def sha256(path):
 h=hashlib.sha256()
 with path.open('rb') as fp:
  for block in iter(lambda:fp.read(1024*1024),b''): h.update(block)
 return h.hexdigest()
def all_text(shapes, flags=None):
 if flags is None: flags=[]
 result=[]
 for shape in shapes:
  if getattr(shape,'has_text_frame',False):
   t=shape.text.strip()
   if t: result.append(t)
  if getattr(shape,'has_table',False):
   for row in shape.table.rows:
    for cell in row.cells:
     if cell.text.strip(): result.append(cell.text.strip())
  try:
   shape_type=shape.shape_type
  except NotImplementedError:
   flags.append('UNRECOGNIZED_SHAPE_TYPE')
   shape_type=None
  if shape_type==6: result.extend(all_text(shape.shapes,flags))
 return result

def main():
 ap=argparse.ArgumentParser()
 ap.add_argument('--input',required=True)
 ap.add_argument('--output',required=True)
 args=ap.parse_args()
 src=Path(args.input).resolve();dst=Path(args.output).resolve()
 if not src.is_dir(): ap.error('input must be a directory')
 if src==dst or src in dst.parents and dst.name=='input': ap.error('unsafe output directory')
 dst.mkdir(parents=True,exist_ok=True)
 manifest=[];audits=[]
 for file in sorted(src.glob('*.pptx')):
  row={'name':file.name,'sha256':sha256(file),'slides':0,'status':'REVIEW','rendered':False,'notes':[]}
  try:
   pres=Presentation(str(file));row['slides']=len(pres.slides)
   for num,slide in enumerate(pres.slides,1):
    shape_flags=[]
    txt='\n'.join(all_text(slide.shapes,shape_flags))
    if 'UNRECOGNIZED_SHAPE_TYPE' in shape_flags:
     audits.append({'file':file.name,'slide':num,'category':'UNRECOGNIZED_SHAPE_TYPE','severity':'REVIEW','evidence':'存在python-pptx未识别的形状；已跳过该形状的递归文本提取','action':'以PowerPoint实际渲染结果为准并目视复核'})
    if not txt: audits.append({'file':file.name,'slide':num,'category':'NO_EXTRACTED_TEXT','severity':'REVIEW','evidence':'页面文本提取为空，必须目视验证','action':'渲染后复核'})
    for cat,terms in CROSS.items():
     for term in terms:
      if term in txt:
       audits.append({'file':file.name,'slide':num,'category':'POSSIBLE_CROSS_DOMAIN','severity':'REVIEW','evidence':f'{cat}: {term}','action':'人工核对是否模板掺杂'})
    if PLACEHOLDER.search(txt): audits.append({'file':file.name,'slide':num,'category':'PLACEHOLDER','severity':'REVIEW','evidence':'存在未填占位符（不记录具体值）','action':'复核模板内容'})
    if IDENTIFIERS.search(txt): audits.append({'file':file.name,'slide':num,'category':'PRIVACY','severity':'REVIEW','evidence':'存在患者识别字段（已隐藏具体值）','action':'脱敏/授权复核'})
   row['notes'].append('文本层静态预检完成；未渲染；内容复核按用户要求跳过')
  except Exception as e:
   row['status']='BLOCKED';row['notes'].append(type(e).__name__+': '+str(e)[:120])
  manifest.append(row)
 (dst/'manifest.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding='utf-8')
 with (dst/'audit.csv').open('w',encoding='utf-8-sig',newline='') as fp:
  writer=csv.DictWriter(fp,fieldnames=['file','slide','category','severity','evidence','action']);writer.writeheader();writer.writerows(audits)
 summary={'files':len(manifest),'issues':len(audits),'format_unchecked':True,'visual_unchecked':True,'clinical_unchecked':True,'auto_publish':False}
 (dst/'decision.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2),encoding='utf-8')
 (dst/'run-report.md').write_text('# 批量预检结果\n\n文件数：%s；疑点数：%s。\n\n**状态：仅完成文本层静态预检，不能据此宣布通过、拼图完成或允许发布。**\n\n下一步：AI逐页复核、完整渲染、视觉验收、专业审核。\n'%(len(manifest),len(audits)),encoding='utf-8')
 print(json.dumps(summary,ensure_ascii=False))
if __name__=='__main__':main()
