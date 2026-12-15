import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from PIL import Image,ImageDraw

BASE=Path(__file__).resolve().parents[1]
SCRIPTS=BASE/'scripts'

class SkillTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.root=Path(self.temp.name)
        self.app=self.root/'dist'/'Mimra.app'
        (self.app/'Contents'/'Resources').mkdir(parents=True)
        (self.app/'Contents'/'MacOS').mkdir(parents=True)
        with (self.app/'Contents'/'Info.plist').open('wb') as f:
            plistlib.dump({'CFBundleDisplayName':'Mimra','CFBundleExecutable':'Mimra',
                           'CFBundleIdentifier':'dev.example.mimra','CFBundleShortVersionString':'1.2.3',
                           'LSMinimumSystemVersion':'14.0','CFBundleIconFile':'Mimra.png'},f)
        (self.app/'Contents'/'MacOS'/'Mimra').write_bytes(b'fake executable')
        icon=Image.new('RGBA',(150,150),(255,255,255,0))
        q=ImageDraw.Draw(icon)
        q.rounded_rectangle((10,10,140,140),radius=28,fill='#7867D8')
        icon.save(self.app/'Contents'/'Resources'/'Mimra.png')
        self.inspect=self.root/'inspection.json'
        self.out=self.root/'artwork'

    def tearDown(self):self.temp.cleanup()

    def call(self,*args,okay=True):
        p=subprocess.run([sys.executable,*map(str,args)],capture_output=True,text=True)
        if okay:self.assertEqual(p.returncode,0,p.stdout+'\n'+p.stderr)
        return p

    def setup_artwork(self,config=None):
        self.call(SCRIPTS/'inspect_project.py','--root',self.root,'--app',self.app,'--output',self.inspect)
        cmd=[SCRIPTS/'render_background.py','--inspection',self.inspect,'--output-dir',self.out]
        if config:
            path=self.root/'dmg.config.json'
            path.write_text(json.dumps(config))
            cmd+=['--config',path]
        self.call(*cmd)

    def test_end_to_end_static_and_builder_dry_run(self):
        self.setup_artwork()
        manifest=json.loads((self.out/'layout.json').read_text())
        self.assertEqual(manifest['app_name'],'Mimra')
        self.assertEqual(manifest['window_points'],[720,460])
        self.assertEqual(manifest['icon_centers'],{'app':[194,274],'applications':[526,274]})
        self.assertEqual(manifest['compatibility'],'macOS 14.0+')
        self.assertEqual(manifest['color_source'],'sampled app icon')
        self.assertTrue((self.out/'layout-preview-QA-ONLY.png').is_file())
        self.call(SCRIPTS/'validate_layout.py',self.out)
        output=self.root/'out'/'Mimra.dmg'
        p=self.call(SCRIPTS/'build_dmg.py','--app',self.app,'--artwork-dir',self.out,
                    '--output',output,'--dry-run')
        data=json.loads(p.stdout)
        self.assertEqual(data['status'],'DRY_RUN_ONLY')
        settings=(self.out/'dmgbuild.settings.py').read_text()
        self.assertIn("'Applications': (526, 274)",settings)
        self.assertIn("'.background'",settings)
        self.assertNotIn('set position of every item',settings)
        self.assertFalse(output.exists())

    def test_nonmatching_app_rejected(self):
        self.setup_artwork()
        second=self.root/'Wrong.app'
        second.mkdir()
        (second/'Contents').mkdir()
        (second/'Contents'/'Info.plist').write_bytes((self.app/'Contents'/'Info.plist').read_bytes())
        p=self.call(SCRIPTS/'build_dmg.py','--app',second,'--artwork-dir',self.out,
                    '--output',self.root/'output.dmg','--dry-run',okay=False)
        self.assertNotEqual(p.returncode,0)
        self.assertIn('different .app filename',p.stderr)

    def test_brand_override_and_long_title(self):
        self.setup_artwork({'primaryColor':'#2233AA','subtitle':'Drop the application into Applications.'})
        d=json.loads((self.out/'layout.json').read_text())
        self.assertEqual(d['primary_color'],'#2233AA')
        self.assertEqual(d['color_source'],'dmg.config.json')
        self.call(SCRIPTS/'validate_layout.py',self.out)

    def test_invalid_color_raises(self):
        self.call(SCRIPTS/'inspect_project.py','--root',self.root,'--app',self.app,'--output',self.inspect)
        config=self.root/'dmg.config.json'
        config.write_text('{"primaryColor": "not_a_hex"}')
        p=self.call(SCRIPTS/'render_background.py','--inspection',self.inspect,
                    '--config',config,'--output-dir',self.out,okay=False)
        self.assertNotEqual(p.returncode,0)

    def test_layout_validator_catches_overlap(self):
        self.setup_artwork()
        file=self.out/'layout.json'
        d=json.loads(file.read_text())
        d['artwork_elements'][0]['bbox']=[190,240,230,270]
        file.write_text(json.dumps(d))
        p=self.call(SCRIPTS/'validate_layout.py',self.out,okay=False)
        self.assertNotEqual(p.returncode,0)

if __name__=='__main__':unittest.main()
