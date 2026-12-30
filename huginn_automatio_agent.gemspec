Gem::Specification.new do |spec|
  spec.name          = 'huginn_automatio_agent'
  spec.version       = '0.1.0'
  spec.authors       = ['Automatio']
  spec.email         = ['support@automatio.ai']

  spec.summary       = 'A Huginn Agent that gives work to the AI agent of Automatio.'
  spec.description   = 'Describe a job in plain words; the agent opens a real browser, does research, writes and runs ' \
                       'code, and the result comes back as a Huginn Event. It can also search the web, read a page ' \
                       'and take a screenshot.'
  spec.homepage      = 'https://automatio.ai'
  spec.license       = 'MIT'
  spec.metadata      = {
    'source_code_uri' => 'https://github.com/automatio-co/huginn_automatio_agent',
    'bug_tracker_uri' => 'https://github.com/automatio-co/huginn_automatio_agent/issues',
    'documentation_uri' => 'https://github.com/automatio-co/huginn_automatio_agent#readme',
  }

  spec.required_ruby_version = '>= 3.2'
  spec.files         = Dir['LICENSE.txt', 'README.md', 'lib/**/*']
  spec.require_paths = ['lib']

  spec.add_development_dependency 'rake', '~> 13.0'
  spec.add_dependency 'huginn_agent'
end
