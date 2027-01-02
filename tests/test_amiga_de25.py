# SPDX-License-Identifier: GPL-3.0-or-later
"""The DE25 Amiga's build description, clocks, constraints and package. No simulator and no Quartus.

Runs in an assembled FES tree: python3 -m unittest tests.test_amiga_de25
"""
from fractions import Fraction
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile
import tomllib
import unittest
from unittest import mock

from boards.de25nano.package.export_core_package import build_identity, verify_record_source_at_revision
from boards.de25nano.producers import build_amiga_package as producer
from boards.de25nano.producers import build_machine_package as shared

ROOT = Path(__file__).resolve().parents[1]
FES = ROOT / 'boards/de25nano'
AMIGA = FES / 'amiga'
MODELS = {'a500': 'fes.amiga', 'a500plus': 'fes.amiga-500plus', 'a600': 'fes.amiga-600', 'a1200': 'fes.amiga-1200',
          'a1230': 'fes.amiga-1200-030', 'a1230fpu': 'fes.amiga-1200-030-fpu', 'cd32': 'fes.amiga-cd32',
          'a4000': 'fes.amiga-4000', 'a4000fast': 'fes.amiga-4000-fast', 'amiganext': 'fes.amiga-next'}
OCS = ('a500', 'a500plus', 'a600')
# The models with a1230_card.sv, and those of them with an FPU.
CARD, FPU = ('a1230', 'a1230fpu', 'a4000'), ('a1230fpu', 'a4000')
FAST = ('a4000fast', 'amiganext')                                          # and with fast_card.sv


def load(path):
    spec = importlib.util.spec_from_file_location('de25_amiga_test_' + path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class Component(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = load(AMIGA / 'build.py')
        cls.files, cls.derived, cls.display = cls.build.board.component_files(
            cls.build, cls.build.board.capture(cls.build), model='a500')
        cls.tcl = cls.files['fes_de25_amiga_standard_hw.tcl'].decode()
        cls.wrapper = cls.files['fes_de25_amiga_standard.sv'].decode()
        lists = re.findall(r'foreach file \{([^}]*)\}', cls.tcl)
        cls.listed = [name for names in lists for name in names.split()]

    def test_the_component_lists_every_file_it_gets(self):
        staged = {Path(name).name for name in self.files} - {
            'fes_de25_amiga_standard_hw.tcl', 'fes_de25_amiga_standard.sv'}
        self.assertEqual(sorted(self.listed), sorted(staged))
        chips = ROOT / 'cores/fes-amiga/rtl'
        shared = ROOT / 'cores/fes-common/rtl'
        rtl = {path.name for folder in (AMIGA, chips, shared / 'm68000', shared / 'm68020', shared / 'm68882', shared / 'fast68k')
               for path in folder.glob('*.sv')} - {'m68ec030.sv'}   # no model has it
        self.assertLessEqual(rtl, {Path(name).name for name in self.files})

    def test_packages_come_before_the_files_that_use_them(self):
        order = [name for name in self.listed if name.endswith('.sv')]
        used = 0
        for name, data in self.files.items():
            for package in set(re.findall(rb'\b(\w+_pkg)::', data)) - {Path(name).stem.encode()}:
                used += 1
                self.assertLess(order.index(package.decode() + '.sv'), order.index(name), name)
        self.assertGreater(used, 10)

    def test_only_machines_with_a_68000_have_its_assignments(self):
        core = self.files['fes_amiga_core.sv'].decode()
        self.assertRegex(core, r'begin : card\n(?:(?!begin : )[\s\S])*\n            a1230_card #\(\.FPU\(FPU\), \.A4000\(A4000\)\) card \(')
        card = (ROOT / 'cores/fes-amiga/rtl/a1230_card.sv').read_text()
        self.assertRegex(card, r'\blogic [^;]*\ben_p\b')
        self.assertRegex(card, r'\n    m68030 #\(.COPROCESSOR\(FPU\)\) cpu \(')
        self.assertRegex(card, r'begin : fpu\n(?:(?!begin : )[\s\S])*\n        m68882 chip \(')
        self.assertRegex(core, r'begin : a500\n(?:(?!begin : )[\s\S])*\n        m68000 cpu \(')
        for model in MODELS:
            nodes = [node for _, _, node in self.build.assignments(model)]
            self.assertEqual(nodes.count('core|a1200.card.card|en_p'), model in CARD, model)
            for chip in ('cpu', 'fpu.chip'):
                self.assertEqual(nodes.count('core|a1200.card.card|' + chip), model in FPU, model)
            self.assertEqual(nodes.count('core|a500.cpu'), 2 if model in OCS else 0, model)

    def test_only_the_fast_680x0_asks_for_more_effort(self):
        for model in MODELS:
            self.assertEqual(bool(self.build.effort_assignments(model)), model in FAST, model)
            nodes = [node for _, _, node in self.build.assignments(model)]
            self.assertEqual(any(node.startswith("core|a1200.fast.card|cpu|") for node in nodes), model in FAST, model)

    def test_only_aga_machines_have_a_clock_for_its_memory(self):
        files, _, _ = self.build.board.component_files(self.build, self.build.board.capture(self.build), model='a1200')
        port = 'sdram_mem_clk mem_clk Input 1'
        self.assertEqual(files['fes_de25_amiga_standard_hw.tcl'].decode().count(port), 1)
        self.assertNotIn(port, self.tcl)
        self.assertRegex(self.wrapper, r'`ifdef FES_AMIGA_1200\n    input  logic +sdram_mem_clk,')
        self.assertEqual({name for name in files if files[name] != self.files.get(name)}, {'fes_de25_amiga_standard_hw.tcl'})
        with self.assertRaises(ValueError):
            self.build.with_clocks(b'', [b'mem_clk'])
        files, _, _ = self.build.board.component_files(self.build, self.build.board.capture(self.build), model='a1230')
        card = files['fes_de25_amiga_standard_hw.tcl'].decode()
        self.assertEqual(card.replace('sdram_cpu_clk cpu_clk Input 1 ', '').count(port), 1)
        self.assertEqual(card.count('sdram_cpu_clk cpu_clk Input 1'), 1)
        self.assertRegex(self.wrapper, r'`ifdef FES_AMIGA_1200_030\n    input  logic +sdram_cpu_clk,')

    def test_the_constraints_name_registers_and_instances_that_exist(self):
        sdc = (AMIGA / 'amiga-clocks.sdc').read_text()
        tables = re.findall(r'foreach \{label[^}]*\} \{\n(.*?)\n\} \{', sdc[:sdc.index('# Coherent PCM')], re.S)
        names = {name for table in tables for nodes in re.findall(r'\{([^{}]*)\}', table)
                 for name in re.findall(r'(?:^| )([\w|]+)', nodes)}
        registers = {name for name in names if '|' not in name}
        instances = {name.split('|')[0] for name in names if '|' in name}
        self.assertEqual(instances, {'transport', 'core', 'gp_crossing', 'display', 'window_control', 'standard'})
        self.assertLessEqual({'video_ready_source', 'cpu_hdmi_owns_scanout', 'hdmi_vsync_sync'}, registers)
        for name in registers:
            self.assertTrue(re.search(r'\blogic (\[1:0\] )?%s = ' % name, self.wrapper), name)
        for name in instances:
            self.assertTrue(re.search(r'\) %s \(\n|^    \w+ %s \(\n' % (name, name), self.wrapper, re.M), name)


    def test_the_a1200s_capture_registers_are_the_ones_constrained(self):
        name, register = re.search(r'\|core\|\*(\w+)\|(\w+)\\\[', (AMIGA / 'amiga-clocks.sdc').read_text()).groups()
        self.assertRegex((AMIGA / 'fes_amiga_core.sv').read_text(), r'\ba1200_sdram #\(\.CARD\(CARD\)\) %s \(' % name)
        self.assertRegex((AMIGA / 'a1200_sdram.sv').read_text(), r'\blogic \[15:0\] %s;' % register)


class Clocks(unittest.TestCase):
    # The colour carriers: 4.43361875 MHz * 32/5 and 315/88 MHz * 8.
    AMIGA_HZ = {'pal': Fraction(443361875, 100) * Fraction(32, 5), 'ntsc': Fraction(315_000_000, 88) * 8}

    @classmethod
    def setUpClass(cls):
        cls.build = load(AMIGA / 'build.py')
        cls.clocks = cls.build.CLOCKS

    def test_the_machine_runs_at_an_amigas_speed(self):
        self.assertEqual(set(self.clocks.MODEL_CLOCKS), set(self.build.MODELS))
        for model, entry in self.clocks.MODEL_CLOCKS.items():
            aga = model not in OCS
            for standard, hz in self.AMIGA_HZ.items():
                plan = entry[standard]
                vco = Fraction(self.clocks.REFERENCE_HZ * plan['m'], plan['n'])
                # The A1200's third clock, exactly three times the machine's, costs accuracy.
                speed, audio = {'pal': (80, 230), 'ntsc': (340, 920)}[standard] if aga else (10, 400)
                self.assertLess(abs(vco / plan['c0'] / hz - 1), Fraction(speed, 1_000_000), model)
                self.assertLess(abs(vco / plan['c1'] / 12_288_000 - 1), Fraction(audio, 1_000_000), model)
                self.assertEqual(plan.get('c2'), plan['c0'] // 3 if aga else None)
                self.assertEqual(plan['c0'] % 3 if aga else 0, 0)
                ratio = 2 if model in CARD else 6 if model in FAST else None
                self.assertEqual(plan.get('c3'), plan['c0'] // ratio if ratio else None)
                # Between the VCOs that FES's reviewed DE25 PLLs have.
                self.assertTrue(2_400_000_000 <= vco <= 4_300_000_000, model)

    def test_the_core_has_the_same_dividers(self):
        wrapper = (AMIGA / 'fes_de25_amiga_standard.sv').read_text()
        c3 = dict(re.findall(r"\b(\w+)_C3 = ((?:\w+ \? 9'd\d+ : )+9'd\d+)", wrapper))
        plans = re.findall(r"\b(\w+)_PLL += \{([^}]*)\}", wrapper)
        for (standard, plan), model in zip(plans, ('a4000fast', 'a4000fast', 'a500', 'a500'), strict=True):
            dividers = self.clocks.MODEL_CLOCKS[model][standard.lower()]
            numbers = [int(n) for n in re.findall(r"9'd(\d+)", plan)]
            names = ('c2', 'c1', 'c0', 'm', 'n') if 'c2' in dividers else ('c1', 'c0', 'm', 'n')
            self.assertEqual(numbers, [dividers[name] for name in names])
            if 'c2' in dividers:
                fast, card, none = (int(n) for n in re.findall(r"9'd(\d+)", c3[standard]))
                self.assertEqual((fast, card, none), (dividers['c3'], self.clocks.MODEL_CLOCKS['a1230'][standard.lower()]['c3'], 0))

    def test_the_constraints_cover_what_pal_is_worse_at(self):
        # The fit's clocks are NTSC's. In PAL an A1200's audio clock is shorter, and half a clock of its SDRAM longer.
        sdc = (AMIGA / 'amiga-clocks.sdc').read_text()
        hold = Fraction(re.search(r'-hold -from \[get_clocks DRAM_CLK\] -to \$memory_clock (\S+)', sdc)[1])
        setup = Fraction(re.search(r'-setup -from \$audio_clock -to \$audio_clock (\S+)', sdc)[1])
        for model, entry in self.clocks.MODEL_CLOCKS.items():
            pal, ntsc = ({key: Fraction(10**9 * plan['n'] * plan.get(key, 0), self.clocks.REFERENCE_HZ * plan['m'])
                          for key in ('c0', 'c1', 'c2', 'c3')} for plan in (entry['pal'], entry['ntsc']))
            for clock in ('c0', 'c2', 'c3'):
                self.assertGreaterEqual(pal[clock], ntsc[clock], model)
            if model in OCS:
                self.assertGreater(pal['c1'], ntsc['c1'])
            else:
                self.assertLess((pal['c2'] - ntsc['c2']) / 2, hold)
                self.assertLess(ntsc['c1'] - pal['c1'], setup)

    def test_each_pll_is_one_of_fes_with_the_reconfiguration_bus(self):
        display = load(FES / 'display/build.py')
        # Every line, but for numbers.
        lines = lambda path: set(re.sub(r'\d+(\.\d+)?', '#', (FES / path).read_text()).splitlines())
        fixed, moving = lines('ramtest_managed/machine_pll_sdram100c3.ip'), lines('ramtest_managed/machine_pll_sweep100.ip')
        for model, entry in self.clocks.MODEL_CLOCKS.items():
            path = AMIGA / entry['pll_ip']
            name = 'a500' if model in OCS else 'a1230' if model in CARD else 'a4000fast' if model in FAST else 'a1200'
            parent = 'machine/machine_pll.ip' if model in OCS else 'ramtest_managed/machine_pll_sdram100c3.ip'
            self.assertEqual(path.name, 'machine_pll_%s.ip' % name)
            self.assertEqual(sha256(path), entry['pll_ip_sha256'])
            self.assertLessEqual(lines(path) - lines(parent), moving - fixed)
            self.assertLessEqual(lines(parent) - lines(path), fixed - moving)
            clock = self.build.model_clock(model)
            self.build.board.machine_pll(self.build, display, path.read_bytes(), model)
            self.assertEqual(clock['pll_ip'], 'sources/misteross/boards/de25nano/amiga/' + path.name)
            self.assertEqual(clock['pll_parameters']['gui_en_hvio_reconf'], 'true')
            self.assertEqual(clock['sdram_clocks'], () if model in OCS else (('mem_clk', 2), ('cpu_clk', 3)) if model in (*CARD, *FAST)
                             else (('mem_clk', 2),))
        with self.assertRaises(ValueError):
            self.build.board.machine_pll(self.build, display, (FES / 'machine/machine_pll.ip').read_bytes(), 'a500')
        with self.assertRaises(ValueError):
            self.build.model_clock('a1000')

    def test_the_sound_leaves_at_48_khz(self):
        wrapper = (AMIGA / 'fes_de25_amiga_standard.sv').read_text()
        ratios = re.findall(r"\b(\w+)_INC = 16'd(\d+), \1_MOD = 16'd(\d+);", wrapper)
        for (standard, inc, mod), model in zip(ratios, ('a1200', 'a1200', 'a500', 'a500'), strict=True):
            entry = self.clocks.MODEL_CLOCKS[model][standard.lower()]
            hz = Fraction(self.clocks.REFERENCE_HZ * entry['m'], entry['n'] * entry['c0'])
            # The A1200's ratios are rounded, by less than a sample in a minute.
            self.assertLess(abs(hz * int(inc) / int(mod) - 48_000), Fraction(1, 60) if model == 'a1200' else Fraction(1, 10**9), model)

    def test_the_board_top_gets_the_models_pll_and_stereo_sound(self):
        for model in self.build.MODELS:
            top = self.build.board.top_after(self.build, model)
            self.assertIn(f"for the {model}'s", top)
            self.assertIn('.left_sample(standard_audio_left), .right_sample(standard_audio_right),', top)
            self.assertIn('.fes_scanout_sdram_clk(DRAM_CLK)', top)


class Signoff(unittest.TestCase):
    def test_the_bases_match_the_constraints_and_the_shared_sources(self):
        table = load(AMIGA / 'signoff_bases.py')
        self.assertEqual(ROOT / table.TABLE, AMIGA / 'signoff_bases.py')
        for name, expected in table.SOURCES.items():
            self.assertEqual(sha256(ROOT / name), expected, name)
        sdc = (AMIGA / 'amiga-clocks.sdc').read_text().splitlines()
        for line in (*table.WINDOW_BASE_SDC, *table.WINDOW_FAULT_SDC, *table.MIN_SCANOUT_SDC):
            self.assertIn(line, sdc)
        self.assertIs(table.select_bases({}), table.BASES)

    def test_the_core_advisories_admit_the_fitted_registers_and_no_others(self):
        # The rows of the first fits: A500 and A1200, PAL, seed 1.
        from boards.de25nano.scanout import machine_findings
        table = load(AMIGA / 'signoff_bases.py')
        core = 'soc_inst|subsys_periph|fes_scanout|fes_scanout|core|'

        def report(rule, title, header, rows):
            lines = [f'; {rule} - {title} ; Low ; {len(rows)} ; 0 ;', 'Status: FAIL', f'; {rule} - {title} ;', header]
            return '\n'.join(lines + rows) + '\n'

        def tension(*names):
            return report('TMC-20602', 'Registers with High Timing Path Endpoint Tension',
                          '; Register Name ; Register Location ; Number of Endpoints ; Endpoint Centroid ; '
                          'Average Distance of Endpoints to Centroid ; '
                          'Total Distance of Endpoints to Centroid (Tension) ; Waived ;',
                          [f'; {name} ; (94, 30) ; 9688 ; (88, 24) ; 26 ; 260036 ;  ;' for name in names])

        def both(name, asynchronous='--', number=0):
            return report('LNT-30010', 'Nets Driving both Reset and Clock Enable Signals',
                          '; Driver ; Asynchronous Reset Signal ; Synchronous Reset Signal ; Clock Enable Signal ; '
                          'Number of Asynchronous Reset Signals ; Number of Synchronous Reset Signals ; '
                          'Number of Clock Enable Signals ; Waived ;',
                          [f'; {name} ; {asynchronous} ; {core}a|SCLR ; {core}b|ENA ; {number} ; 11 ; 27 ;  ;'])

        def pipeline(bus):
            return report('FLP-40006', 'Pipelining Registers That Might Be Recoverable',
                          '; Bus Name ; Recommended Pipeline Stage Adjustment ; Minimum Average Slack ; Bus Width ; Waived ;',
                          [f'; {bus} ; -1 ; 5.09 ; 24 ;  ;'])

        def review(text, rule):
            bases = [basis for basis in table.BASES if basis['rule'] == rule]
            return machine_findings.review(text, '', bases)

        machine = [f'{core}{model}.machine|phase_q[{bit}]' for model in ('a500', 'a1200') for bit in range(3)]
        bus = [f'{core}a1200.plain.cpu|cpu|g_020.bus|left[{bit}]' for bit in range(3)]
        (entry,) = review(tension(*machine, *bus, machine[0] + '~DUPLICATE'), 'TMC-20602')
        self.assertEqual((entry['violations'], entry['groups'][0]['rows']), (10, 10))
        fast = [f'{core}a1200.fast.card|cpu|{name}' for name in ('w_x[0]', 'w.v~DUPLICATE_Duplicate_2', 'mem|s[2]',
                                                                  'w.u.st~BLOCK_INPUT_MUX_PASSTHROUGH_X73_Y26_N0_I20_dff')]
        (entry,) = review(tension(*machine, *fast), 'TMC-20602')
        self.assertEqual([group['rows'] for group in entry['groups']], [6, 4])
        self.assertEqual(review(pipeline(core + 'a1200.fast.card|cpu|d.fall'), 'FLP-40006')[0]['violations'], 1)
        self.assertEqual(review(both(machine[3]), 'LNT-30010')[0]['violations'], 1)
        for text, rule in ((tension(core + 'a1200.plain.cpu|cpu|g_020.bus|a[1]'), 'TMC-20602'),
                           (tension(core + 'a1200.fast.card|bridge|busy'), 'TMC-20602'),
                           (tension(machine[0].replace('|core|', '|display|')), 'TMC-20602'),
                           (pipeline(core + 'a1200.machine|d.fall'), 'FLP-40006'),
                           (both(core + 'a1200.machine|sys_rst'), 'LNT-30010'),
                           (both(core + 'a500.cpu|cpu_rst'), 'LNT-30010'),
                           (both(machine[3], core + 'c|CLRN', 1), 'LNT-30010')):
            with self.assertRaises(machine_findings.BuildError):
                review(text, rule)


class Package(unittest.TestCase):
    REPOSITORY = 'https://github.com/fes-system/fes'
    INTERFACES = {'fes.persistence.words', 'fes.machine.model', 
        'fes.video.fixed-720p60', 'fes.keyboard.hid', 'fes.gamepad.ports', 'fes.audio.pcm-s16-stereo-48k',
        'fes.video.session-display', 'fes.fabric.video.display-plane', 'fes.mouse.relative', 'fes.memory.hps-ddr',
        'fes.capture.de25-native', 'fes.fabric.firmware-upload', 'fes.fabric.de25-hps-window', 'fes.fabric.de25-scanout'}
    DISKS = {'fes.media.ata-disk', 'fes.fabric.de25-ata-paged', 'fes.fabric.de25-ata-paged-large',
             'fes.media.pc-floppy', 'fes.media.pc-floppy-adf', 'fes.media.pc-floppy-tracks'}

    @classmethod
    def setUpClass(cls):
        # The captured sources in a repository of their own. The payload is made up:
        # this checks a package's description, not a build.
        temp = tempfile.TemporaryDirectory(prefix='de25-amiga-producer-test-')
        cls.addClassCleanup(temp.cleanup)
        cls.root = Path(temp.name) / 'sources/misteross'
        spec = producer.MACHINE.selected_spec(ROOT, None)
        cls.captured = {model: spec.board.capture(spec, model=model) for model in MODELS}
        data = {str(Path(name).relative_to('sources/misteross')): value
                for captured in cls.captured.values() for name, value in captured.items()}
        for name in (producer.RECIPE, shared.SHARED, shared.ABI, 'boards/de25nano/build.py',
                     'boards/de25nano/producers/__init__.py', 'boards/de25nano/producers/build_menu_package.py',
                     'boards/de25nano/quartus.lock', 'boards/de25nano/package/core_package.py',
                     'boards/de25nano/package/export_core_package.py', *shared.REVIEW_INPUTS):
            data.setdefault(name, (ROOT / name).read_bytes())
        for name in shared.SOURCE_ROOTS:
            if not Path(name).suffix and not any(path.startswith(name + '/') for path in data):
                data[name + '/fixture.v'] = b'// source closure fixture\n'
        data['.gitignore'] = b'__pycache__/\n'
        for name, value in data.items():
            path = cls.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(value)
        git = ['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid']
        for command in (['init', '-q'], ['remote', 'add', 'origin', cls.REPOSITORY], ['add', '.'],
                        ['commit', '-qm', 'fixture']):
            subprocess.run(git + command, cwd=cls.root, check=True)
        cls.revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=cls.root, text=True).strip()
        cls.payload = cls.root / 'core.rbf'
        cls.payload.write_bytes(b'made-up payload')

    def record(self, model):
        tools = {name: 'made-up ' + name for name in ('quartus', 'qsys', 'ipgenerate', 'pfg')}
        return producer.create_build_record(self.root, self.REPOSITORY, self.revision, tools,
                                            {'toolchain': 'quartus', 'fixture': True}, self.captured[model], model=model)

    def test_the_producer_takes_every_recipes_options(self):
        # core_dev.py prepare hands them to both functions.
        contract = tomllib.loads((ROOT / 'cores/fes-amiga/fes/core.toml').read_text())
        for recipe in contract['recipes']:
            options = dict(recipe.get('producer_options', {}), identity_version=2)
            with self.subTest(core=recipe['core_id']):
                # The fixture is not a FES checkout, so only the call is checked.
                with mock.patch.object(shared, 'require_clean_source', return_value='checked'):
                    self.assertEqual(producer._require_clean_source(self.root, **options), 'checked')
                self.assertEqual(MODELS[options.get('model', 'a500')], recipe['core_id'])

    def test_each_model_is_a_package_of_its_own(self):
        identities = set()
        for model, core_id in MODELS.items():
            record = self.record(model)
            identities.add(build_identity(record))
            parameters = json.loads(record)['parameters']
            self.assertEqual((parameters['core_id'], parameters['model']), (core_id, model))
            firmware = {'a500': 262144, 'cd32': 1048576, 'amiganext': 1048576}.get(model, 524288)
            self.assertEqual(parameters['firmware_bytes'], firmware)
            self.assertEqual(parameters['firmware_delivery'], 'gp-firmware-upload-v1')
            self.assertEqual(parameters['guest_memory'], 'hps-window')
            self.assertEqual(parameters['machine_clock_hz'],
                             28636364 if model in OCS else 28645833)     # what the fit is for
            manifest = tomllib.loads(producer.manifest(record, self.payload, root=self.root).decode())
            self.assertEqual(manifest['core']['id'], core_id)
            # One producer makes every model, so the name is the family's.
            self.assertEqual(manifest['core']['name'], 'Amiga')
            self.assertEqual(manifest['abi'], {'id': 'fes.computer', 'major': 1, 'minor': 1})
            self.assertEqual({item['id'] for item in manifest['interfaces']},
                             self.INTERFACES | ({'fes.media.atapi-cd', 'fes.fabric.de25-save-memory'} if model == 'cd32' else self.DISKS))
            self.assertEqual(manifest['source']['license'], 'GPL-3.0-or-later')
            self.assertEqual(json.loads(producer.MACHINE.rom_map(record, self.payload))['source_size'], firmware)
        self.assertEqual(len(identities), len(MODELS))
        verify_record_source_at_revision(self.root, record)
        with self.assertRaisesRegex(shared.BuildError, 'no model'):
            producer.create_build_record(self.root, self.REPOSITORY, self.revision,
                                         {name: 'made-up' for name in ('quartus', 'qsys', 'ipgenerate', 'pfg')},
                                         {'toolchain': 'quartus'}, self.captured['a500'], model='a1000')

    def test_the_menu_offers_both_standards(self):
        options = json.loads((ROOT / 'cores/fes-amiga/fes/options.json').read_text())
        self.assertEqual(options['layout'], 'fes.machine.model')
        option, = options['options']
        self.assertEqual((option['word'], option['default']), (0, 'pal'))
        self.assertEqual({choice['id']: choice['value'] for choice in option['choices']}, {'pal': 0, 'ntsc': 1})

    def test_the_family_file_builds_these_cores(self):
        family = tomllib.loads((ROOT / 'cores/fes-amiga/fes/core.toml').read_text())
        self.assertEqual(family['cores'], list(MODELS.values()))
        self.assertEqual(ROOT / family['de25']['producer'], ROOT / producer.RECIPE)
        built = {recipe['core_id']: recipe.get('producer_options', {}).get('model', 'a500')
                 for recipe in family['recipes']}
        self.assertEqual(built, {core_id: model for model, core_id in MODELS.items()})
        for recipe in family['recipes']:
            model = built[recipe['core_id']]
            self.assertEqual(recipe.get('producer_arguments', ['--model', 'a500']), ['--model', model])

    def test_smoke_rom_is_the_diagnostic(self):
        core = ROOT / 'cores/fes-amiga'
        image, at = bytearray(b'\xff' * 0x40000), 0
        for word in re.sub(r'//.*', '', (core / 'diagnostic/a500_diag.hex').read_text()).split():
            if word.startswith('@'):
                at = 2 * int(word[1:], 16)
            else:
                image[at:at + 2] = bytes.fromhex(word)
                at += 2
        self.assertEqual(hashlib.sha256(image).hexdigest(), sha256(core / 'fes/smoke.rom'))


if __name__ == '__main__':
    unittest.main()
