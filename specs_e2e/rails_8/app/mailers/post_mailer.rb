# Sent when a post is created, for the appEmails end-to-end specs.
class PostMailer < ActionMailer::Base
  default from: 'posts@example.com'

  def created(post)
    @post = post
    attachments['post.txt'] = post.title
    mail(to: 'editor@example.com', subject: "New post: #{post.title}")
  end
end
